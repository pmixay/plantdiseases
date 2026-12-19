package com.plantdiseases.app.data.repository

import com.plantdiseases.app.auth.AuthRepository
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

/** In-memory live frames only. Confirmation does not create scan history or retain uploads. */
class LiveScanRepository @Inject constructor(
    private val api: PlantApiClient,
    private val auth: AuthRepository,
) {
    /** One Gamma allowance, including when a 401 makes the auth layer refresh its token. */
    suspend fun confirm(
        frames: List<ByteArray>,
        expectedSessionId: String? = null,
    ): Result<LiveConfirmation> = withContext(Dispatchers.IO) {
        if (frames.size !in 1..MAX_FRAMES || frames.any { it.size !in 1..MAX_FRAME_BYTES }) {
            return@withContext Result.failure(IllegalArgumentException("Invalid live frame count or size"))
        }
        val requestId = UUID.randomUUID().toString()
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
            response.meteredDenialOrNull(MeteredFeature.ANALYSIS)?.let { throw it }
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

    /** A separate user-initiated PlantNet lookup for one metadata-free whole-plant JPEG. */
    suspend fun identifyWholePlant(
        jpeg: ByteArray,
        locale: String,
        expectedSessionId: String,
    ): Result<IdentifyResponse> = withContext(Dispatchers.IO) {
        if (jpeg.size !in 1..MAX_FRAME_BYTES) {
            return@withContext Result.failure(IllegalArgumentException("Invalid whole-plant frame size"))
        }
        val requestId = UUID.randomUUID().toString()
        val image = jpeg.copyOf()
        auth.authenticatedCall(expectedSessionId) { token ->
            val response = api.httpClient.post("api/identify") {
                metered(token, requestId)
                parameter("organ", "auto")
                parameter("locale", if (locale.startsWith("ru", ignoreCase = true)) "ru" else "en")
                setBody(MultiPartFormDataContent(formData { append("image", image, FRAME_HEADERS) }))
            }
            response.meteredDenialOrNull(MeteredFeature.IDENTIFICATION)?.let { throw it }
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

        private val FRAME_HEADERS = Headers.build {
            append(HttpHeaders.ContentType, "image/jpeg")
            append(HttpHeaders.ContentDisposition, "filename=\"frame.jpg\"")
        }
    }
}
