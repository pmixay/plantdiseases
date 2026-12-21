package com.plantdiseases.app.data.repository

import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.model.IdentifyResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.diagnosticContractViolation
import com.plantdiseases.app.data.remote.PlantApiClient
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
    /** Whether the account session that started a pass is still the signed-in one. */
    fun isCurrent(sessionId: String): Boolean =
        (auth.state.value as? AuthState.Authenticated)?.session?.sessionId == sessionId

    /** The pass's frames for Gamma, with Frontier on the hardest. One batch per pass id. */
    suspend fun confirm(
        frames: List<ByteArray>,
        passId: String,
        expectedSessionId: String? = null,
    ): Result<LiveConfirmation> = withContext(Dispatchers.IO) {
        if (frames.size !in 1..MAX_FRAMES || frames.any { it.size !in 1..MAX_FRAME_BYTES }) {
            return@withContext Result.failure(IllegalArgumentException("Invalid live frame count or size"))
        }
        val requestId = passId.asPassId()
            ?: return@withContext Result.failure(IllegalArgumentException("Invalid live pass id"))
        auth.authenticatedCall(expectedSessionId) { token ->
            val response = api.httpClient.post("api/live/confirm") {
                metered(token, requestId)
                setBody(
                    MultiPartFormDataContent(
                        formData {
                            frames.forEach { append("frames", it, FRAME_HEADERS) }
                        },
                    ),
                )
            }
            response.meteredDenialOrNull(MeteredFeature.LIVE_SCAN)?.let { throw it }
            response.protectedBody<LiveConfirmation>().also { confirmation ->
                val expected = if (confirmation.available) frames.size else 0
                if (confirmation.results.size != expected) {
                    throw InvalidAnalysisResponseException("Live confirmation frame count mismatch")
                }
                confirmation.results.forEach { result ->
                    result.diagnosticContractViolation()?.let { throw InvalidAnalysisResponseException(it) }
                }
            }
        }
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
