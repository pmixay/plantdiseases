package com.plantdiseases.app.data.repository

import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.IdentifyResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.diagnosticContractViolation
import com.plantdiseases.app.data.remote.PlantApiClient
import io.ktor.client.plugins.onUpload
import io.ktor.client.request.forms.MultiPartFormDataContent
import io.ktor.client.request.forms.formData
import io.ktor.client.request.parameter
import io.ktor.client.request.post
import io.ktor.client.request.setBody
import io.ktor.http.Headers
import io.ktor.http.HttpHeaders
import java.util.UUID
import javax.inject.Inject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The two uploads of a live pass, from memory. [LiveScanStore] keeps the finished result on the phone.
 * Both calls carry the pass id as their idempotency key, so the server charges
 * one live scan for the plant however many of the two a pass makes.
 */
class LiveScanRepository @Inject constructor(
    private val api: PlantApiClient,
    private val auth: AuthRepository,
) {
    /**
     * Whether the account session that started a pass is still the one on this phone. An account
     * server that cannot be reached for a new token does not sign anybody out, and neither does
     * the second look at the stored account that [confirm] may ask for.
     */
    fun isCurrent(sessionId: String): Boolean = when (val state = auth.state.value) {
        is AuthState.Authenticated -> state.session.sessionId == sessionId
        is AuthState.Unavailable -> state.lastAuthenticated?.session?.sessionId == sessionId
        AuthState.Restoring -> true
        else -> false
    }

    /**
     * The pass's frames for Gamma, with Frontier on the hardest. One batch per pass id. [onSent]
     * gets the uploaded share of the latest attempt, exactly 1 once all of it left the phone.
     */
    suspend fun confirm(
        frames: List<ByteArray>,
        passId: String,
        expectedSessionId: String? = null,
        onSent: (Float) -> Unit = {},
    ): Result<LiveConfirmation> = withContext(Dispatchers.IO) {
        if (frames.size !in 1..MAX_FRAMES || frames.any { it.size !in 1..MAX_FRAME_BYTES }) {
            return@withContext Result.failure(IllegalArgumentException("Invalid live frame count or size"))
        }
        val requestId = passId.asPassId()
            ?: return@withContext Result.failure(IllegalArgumentException("Invalid live pass id"))
        // After a token refresh that failed on the network every call is refused until this. The
        // photos must not wait for a visit to the account screen.
        if (auth.state.value is AuthState.Unavailable) auth.restore()
        auth.authenticatedCall(expectedSessionId) { token ->
            onSent(0f)
            val response = api.httpClient.post("api/live/confirm") {
                metered(token, requestId)
                setBody(
                    MultiPartFormDataContent(
                        formData {
                            frames.forEach { append("frames", it, FRAME_HEADERS) }
                        },
                    ),
                )
                onUpload { sent, total -> if (total != null && total > 0) onSent(sent.toFloat() / total) }
            }
            // An expired token is refused before the photos are read. Unless the refresh brings a
            // second attempt, nothing was sent.
            if (response.status.value == 401) onSent(0f)
            response.meteredDenialOrNull(MeteredFeature.LIVE_SCAN)?.let { throw it }
            // A burst of requests is told when to come back. The daily limit of a network is not.
            if (response.status.value == 429 && response.headers[HttpHeaders.RetryAfter] != null) {
                throw RateLimitException()
            }
            response.protectedBody<LiveConfirmation>().usable(frames.size)
        }
    }

    /**
     * The batch must match the frames one to one. A broken answer for one leaf leaves that leaf
     * without an answer and keeps the others, which are already paid for.
     */
    private fun LiveConfirmation.usable(frames: Int): LiveConfirmation {
        val violations = results.map { it.diagnosticContractViolation() }
        val problem = when {
            results.size != (if (available) frames else 0) -> "Live confirmation frame count mismatch"
            available && violations.none { it == null } -> violations.first()
            else -> null
        }
        if (problem != null) throw InvalidAnalysisResponseException(problem)
        return copy(
            results = results.zip(violations) { result, violation ->
                if (violation == null) result else AnalysisResponse(available = false)
            },
        )
    }

    /** The pass's PlantNet lookup for one metadata-free whole-plant JPEG. One per pass id. */
    suspend fun identifyWholePlant(
        jpeg: ByteArray,
        passId: String,
        locale: String,
        expectedSessionId: String,
    ): Result<IdentifyResponse> = withContext(Dispatchers.IO) {
        if (jpeg.size !in 1..MAX_FRAME_BYTES) {
            return@withContext Result.failure(IllegalArgumentException("Invalid whole-plant frame size"))
        }
        val requestId = passId.asPassId()
            ?: return@withContext Result.failure(IllegalArgumentException("Invalid live pass id"))
        val image = jpeg.copyOf()
        auth.authenticatedCall(expectedSessionId) { token ->
            val response = api.httpClient.post("api/live/identify") {
                metered(token, requestId)
                parameter("organ", "auto")
                parameter("locale", if (locale.startsWith("ru", ignoreCase = true)) "ru" else "en")
                setBody(MultiPartFormDataContent(formData { append("image", image, FRAME_HEADERS) }))
            }
            response.meteredDenialOrNull(MeteredFeature.LIVE_SCAN)?.let { throw it }
            when (response.status.value) {
                400, 415 -> throw UnsupportedImageException()
                429 -> throw RateLimitException()
                503 -> throw ServerStartingException()
                else -> response.protectedBody<IdentifyResponse>()
            }
        }
    }

    companion object {
        const val MAX_FRAMES = 8
        const val MAX_FRAME_BYTES = 1024 * 1024

        /** The server accepts only a UUID as the operation id. */
        private fun String.asPassId(): String? = runCatching { UUID.fromString(this).toString() }.getOrNull()

        private val FRAME_HEADERS = Headers.build {
            append(HttpHeaders.ContentType, "image/jpeg")
            append(HttpHeaders.ContentDisposition, "filename=\"frame.jpg\"")
        }
    }
}
