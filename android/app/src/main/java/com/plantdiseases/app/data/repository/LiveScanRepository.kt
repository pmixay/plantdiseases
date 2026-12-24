package com.plantdiseases.app.data.repository

import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.auth.AuthenticationUnavailableException
import com.plantdiseases.app.data.account.AccountApiException
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.IdentifyResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.LiveEvent
import com.plantdiseases.app.data.model.diagnosticContractViolation
import com.plantdiseases.app.data.remote.PlantApiClient
import com.plantdiseases.app.util.ConnectivityObserver
import io.ktor.client.request.forms.MultiPartFormDataContent
import io.ktor.client.request.forms.formData
import io.ktor.client.request.header
import io.ktor.client.request.parameter
import io.ktor.client.request.post
import io.ktor.client.request.preparePost
import io.ktor.client.request.setBody
import io.ktor.client.statement.HttpResponse
import io.ktor.client.statement.bodyAsChannel
import io.ktor.http.ContentType
import io.ktor.http.Headers
import io.ktor.http.HttpHeaders
import io.ktor.http.contentType
import io.ktor.utils.io.readLineStrict
import java.io.IOException
import java.util.UUID
import javax.inject.Inject
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json

/**
 * The two uploads of a live pass, from memory. [LiveScanStore] keeps the finished result on the phone.
 * Both calls carry the pass id as their idempotency key, so the server charges
 * one live scan for the plant however many requests and retries the pass takes.
 */
class LiveScanRepository(
    private val api: PlantApiClient,
    private val auth: AuthRepository,
    override val online: Flow<Boolean>,
) : LiveUploads {
    @Inject
    constructor(api: PlantApiClient, auth: AuthRepository, connectivity: ConnectivityObserver) :
        this(api, auth, connectivity.isOnline)

    private val restoring = Mutex()

    override val account: Flow<String?> = auth.state
        .map { (it as? AuthState.Authenticated)?.session?.sessionId }
        .distinctUntilChanged()

    /** An account that cannot be checked right now is not a signed-out one: that happens offline. */
    override fun isCurrent(owner: String?): Boolean = when (val state = auth.state.value) {
        is AuthState.Authenticated -> owner == null || state.session.sessionId == owner
        is AuthState.Unavailable -> owner == null || state.lastAuthenticated?.session?.sessionId == owner
        is AuthState.Restoring -> true
        is AuthState.Guest, is AuthState.ProfileRequired -> owner == null
    }

    override suspend fun confirm(
        frames: List<ByteArray>,
        passId: String,
        sessionId: String?,
        onUpdate: suspend (LiveUpdate) -> Unit,
    ): Result<LiveConfirmation> = withContext(Dispatchers.IO) {
        if (frames.size !in 1..MAX_FRAMES || frames.any { it.size !in 1..MAX_FRAME_BYTES }) {
            return@withContext Result.failure(IllegalArgumentException("Invalid live frame count or size"))
        }
        val requestId = passId.asPassId()
            ?: return@withContext Result.failure(IllegalArgumentException("Invalid live pass id"))
        call(sessionId) { token ->
            api.httpClient.preparePost("api/live/confirm") {
                metered(token, requestId)
                header(HttpHeaders.Accept, EVENT_STREAM.toString())
                setBody(
                    MultiPartFormDataContent(
                        formData {
                            frames.forEach { append("frames", it, FRAME_HEADERS) }
                        },
                    ),
                )
            }.execute { response ->
                response.refusalOrNull()?.let { throw it }
                if (response.contentType()?.match(EVENT_STREAM) == true) {
                    response.readEvents(frames.size, onUpdate)
                } else {
                    response.protectedBody<LiveConfirmation>().also {
                        it.requireAnswersFor(frames.size)
                        if (it.available) onUpdate(LiveUpdate.Accepted)
                    }
                }
            }
        }
    }

    override suspend fun identifyWholePlant(
        jpeg: ByteArray,
        passId: String,
        locale: String,
        sessionId: String?,
    ): Result<IdentifyResponse> = withContext(Dispatchers.IO) {
        if (jpeg.size !in 1..MAX_FRAME_BYTES) {
            return@withContext Result.failure(IllegalArgumentException("Invalid whole-plant frame size"))
        }
        val requestId = passId.asPassId()
            ?: return@withContext Result.failure(IllegalArgumentException("Invalid live pass id"))
        val image = jpeg.copyOf()
        call(sessionId) { token ->
            val response = api.httpClient.post("api/live/identify") {
                metered(token, requestId)
                parameter("organ", "auto")
                parameter("locale", if (locale.startsWith("ru", ignoreCase = true)) "ru" else "en")
                setBody(MultiPartFormDataContent(formData { append("image", image, FRAME_HEADERS) }))
            }
            response.refusalOrNull()?.let { throw it }
            response.protectedBody<IdentifyResponse>()
        }
    }

    /** One request as the account session [sessionId], with one token refresh, or as a guest. */
    private suspend fun <T> call(sessionId: String?, block: suspend (token: String?) -> T): Result<T> {
        val result = try {
            if (sessionId == null) {
                Result.success(unbroken { block(null) })
            } else {
                restoreAccount(sessionId)
                auth.authenticatedCall(sessionId) { token -> unbroken { block(token) } }
            }
        } catch (failure: CancellationException) {
            throw failure
        } catch (failure: Exception) {
            Result.failure(failure)
        }
        val failure = result.exceptionOrNull() ?: return result
        return Result.failure(if (failure.isTemporary()) LiveRetryException(cause = failure) else failure)
    }

    /**
     * A token refresh that fails offline locks the account until somebody restores it, and until
     * then no retry would leave the phone. Both uploads of a pass may ask at once: one restore is enough.
     */
    private suspend fun restoreAccount(sessionId: String) {
        restoring.withLock {
            val locked = auth.state.value as? AuthState.Unavailable
            if (locked?.lastAuthenticated?.session?.sessionId == sessionId) auth.restore()
        }
    }

    companion object {
        const val MAX_FRAMES = 8
        const val MAX_FRAME_BYTES = 1024 * 1024

        /** Far above any answer about one photo. Keeps a broken stream from filling the memory. */
        private const val MAX_LINE_BYTES = 1024L * 1024
        private const val MAX_RETRY_AFTER_SECONDS = 30L
        private val EVENT_STREAM = ContentType("application", "x-ndjson")
        private val EVENTS = Json {
            ignoreUnknownKeys = true
            coerceInputValues = true
        }

        /** The server accepts only a UUID as the operation id. */
        private fun String.asPassId(): String? = runCatching { UUID.fromString(this).toString() }.getOrNull()

        private val FRAME_HEADERS = Headers.build {
            append(HttpHeaders.ContentType, "image/jpeg")
            append(HttpHeaders.ContentDisposition, "filename=\"frame.jpg\"")
        }

        /** Why the server did not take the request, as an error that says whether to send it again. */
        private fun HttpResponse.refusalOrNull(): Exception? {
            val wait = headers[HttpHeaders.RetryAfter]?.trim()?.toLongOrNull()
                ?.coerceIn(1, MAX_RETRY_AFTER_SECONDS)
                ?.times(1000)
            val denial = meteredDenialOrNull(MeteredFeature.LIVE_SCAN)
            return when {
                denial != null -> denial
                // The daily limit per address names no wait. The request limiter does.
                status.value == 429 && wait == null -> RateLimitException()
                status.value == 429 || status.value >= 500 -> LiveRetryException(wait)
                else -> null
            }
        }

        /** Read the streamed answer to its `done`. A stream that ends before it was cut off. */
        private suspend fun HttpResponse.readEvents(
            count: Int,
            onUpdate: suspend (LiveUpdate) -> Unit,
        ): LiveConfirmation {
            val lines = bodyAsChannel()
            val results = arrayOfNulls<AnalysisResponse>(count)
            while (true) {
                val line = lines.readLineStrict(MAX_LINE_BYTES) ?: throw IOException("The live answer was cut off")
                val event = EVENTS.decodeFromString<LiveEvent>(line)
                when (event.event) {
                    "accepted" -> onUpdate(LiveUpdate.Accepted)
                    "leaf" -> {
                        val result = event.result.checked()
                        if (event.index in results.indices) results[event.index] = result
                        onUpdate(LiveUpdate.Leaf(event.index, result))
                    }
                    "done" -> return LiveConfirmation(true, results.map { it.checked() }, event.frontier)
                    "error" -> throw if (event.retry) LiveRetryException() else LiveCheckFailedException(event.detail)
                }
            }
        }

        private fun LiveConfirmation.requireAnswersFor(count: Int) {
            val expected = if (available) count else 0
            if (results.size != expected) {
                throw InvalidAnalysisResponseException("Live confirmation frame count mismatch")
            }
            results.forEach { it.checked() }
        }

        private fun AnalysisResponse?.checked(): AnalysisResponse {
            val violation = if (this == null) "Live answer without a result" else diagnosticContractViolation()
            if (this == null || violation != null) throw InvalidAnalysisResponseException(violation.orEmpty())
            return this
        }

        /** A connection that dies can cancel the request and not the caller. Report it as the lost connection it is. */
        private suspend fun <T> unbroken(block: suspend () -> T): T = try {
            block()
        } catch (failure: CancellationException) {
            currentCoroutineContext().ensureActive()
            throw IOException("The live connection was lost", failure)
        }

        private fun Throwable.isTemporary() =
            this is IOException ||
                this is AuthenticationUnavailableException ||
                (this is AccountApiException && statusCode >= 500)
    }
}
