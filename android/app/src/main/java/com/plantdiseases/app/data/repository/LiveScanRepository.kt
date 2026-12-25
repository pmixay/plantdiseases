package com.plantdiseases.app.data.repository

import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.account.AccountApiException
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.IdentifyResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.LiveEvent
import com.plantdiseases.app.data.model.LiveReportReceipt
import com.plantdiseases.app.data.model.diagnosticContractViolation
import com.plantdiseases.app.data.remote.PlantApiClient
import com.plantdiseases.app.util.AppJson
import com.plantdiseases.app.util.ConnectivityObserver
import io.ktor.client.plugins.onUpload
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
import io.ktor.http.content.TextContent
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
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext

/**
 * The two uploads of a live pass, from memory. [LiveScanStore] keeps the finished result on the phone.
 * Both calls carry the pass id as their idempotency key, so the server charges
 * one live scan for the plant however many requests and retries the pass takes.
 */
class LiveScanRepository(
    private val api: PlantApiClient,
    private val auth: AuthRepository,
    /** Whether the phone can reach the server right now. */
    val online: Flow<Boolean>,
) {
    @Inject
    constructor(api: PlantApiClient, auth: AuthRepository, connectivity: ConnectivityObserver) :
        this(api, auth, connectivity.isOnline)

    /**
     * Whether the account session that started a pass is still the one on this phone. An account
     * server that cannot be reached for a new token does not sign anybody out, and neither does
     * the second look at the stored account that [confirm] may ask for. A guest's pass has no
     * [owner] and belongs to the phone, also after a sign-in.
     */
    fun isCurrent(owner: String?): Boolean = when (val state = auth.state.value) {
        is AuthState.Authenticated -> owner == null || state.session.sessionId == owner
        is AuthState.Unavailable -> owner == null || state.lastAuthenticated?.session?.sessionId == owner
        AuthState.Restoring -> true
        else -> owner == null
    }

    /** The account session that can pay for a pass right now, or null for a guest. */
    suspend fun payer(): String? {
        val settled = auth.state.first { it != AuthState.Restoring }
        return (settled as? AuthState.Authenticated)?.session?.sessionId
    }

    /**
     * The pass's frames for Gamma, with Frontier on the hardest, paid by the account session [payer]
     * or by a guest. The same frames under the same pass id may go out again and cost nothing more.
     * With [views] the frames are several photos of each leaf, that many for each, and every leaf gets
     * one answer. Without it every frame is a leaf. Only a server whose manifest says so takes [views].
     * [onLeaf] gets the answers one by one, by the index of their leaf and before this returns. A
     * later answer replaces the earlier one. [onSent] gets the uploaded share of the latest attempt,
     * exactly 1 once all of it left the phone.
     */
    suspend fun confirm(
        frames: List<ByteArray>,
        passId: String,
        payer: String?,
        views: List<Int>? = null,
        onLeaf: suspend (index: Int, answer: AnalysisResponse) -> Unit = { _, _ -> },
        onSent: (Float) -> Unit = {},
    ): Result<LiveConfirmation> = withContext(Dispatchers.IO) {
        val leaves = views?.size ?: frames.size
        val grouped = views == null || (views.all { it in 1..MAX_VIEWS } && views.sum() == frames.size)
        if (!grouped || leaves !in 1..MAX_LEAVES || frames.any { it.size !in 1..MAX_FRAME_BYTES }) {
            return@withContext Result.failure(IllegalArgumentException("Invalid live frame count or size"))
        }
        val requestId = passId.asPassId()
            ?: return@withContext Result.failure(IllegalArgumentException("Invalid live pass id"))
        call(payer) { token ->
            onSent(0f)
            api.httpClient.preparePost("api/live/confirm") {
                metered(token, requestId)
                views?.let { parameter("views", it.joinToString(",")) }
                header(HttpHeaders.Accept, EVENT_STREAM.toString())
                setBody(
                    MultiPartFormDataContent(
                        formData {
                            frames.forEach { append("frames", it, FRAME_HEADERS) }
                        },
                    ),
                )
                onUpload { sent, total -> if (total != null && total > 0) onSent(sent.toFloat() / total) }
            }.execute { response ->
                // An expired token is refused before the photos are read. Unless the refresh brings a
                // second attempt, nothing was sent.
                if (response.status.value == 401) onSent(0f)
                response.refusalOrNull()?.let { throw it }
                val answer = if (response.contentType()?.match(EVENT_STREAM) == true) {
                    response.readEvents(leaves, onLeaf)
                } else {
                    response.protectedBody<LiveConfirmation>()
                }
                answer.usable(leaves)
            }
        }
    }

    /** One request as the account session [payer], with one token refresh, or as a guest. */
    private suspend fun <T> call(payer: String?, request: suspend (token: String?) -> T): Result<T> {
        if (payer != null) {
            // After a token refresh that failed on the network every call is refused until this. The
            // photos must not wait for a visit to the account screen.
            auth.restoreIfUnavailable()
            return auth.authenticatedCall(payer) { token -> unbroken { request(token) } }
        }
        return try {
            Result.success(unbroken { request(null) })
        } catch (failure: CancellationException) {
            throw failure
        } catch (_: AccountApiException) {
            // A guest has no session that could be refreshed.
            Result.failure(CommunityRequestException(401))
        } catch (failure: Exception) {
            Result.failure(failure)
        }
    }

    /** A connection that dies can cancel the request and not the caller. Report it as the lost connection it is. */
    private suspend fun <T> unbroken(request: suspend () -> T): T = try {
        request()
    } catch (failure: CancellationException) {
        currentCoroutineContext().ensureActive()
        throw IOException("The live connection was lost", failure)
    }

    /** Why the server did not take the request. [LiveRetryException] when it may be repeated. */
    private fun HttpResponse.refusalOrNull(): Exception? {
        meteredDenialOrNull(MeteredFeature.LIVE_SCAN)?.let { return it }
        val seconds = headers[HttpHeaders.RetryAfter]?.trim()?.toLongOrNull()
        // A burst of requests is told when to come back. The daily limit of a network is not.
        val temporary = status.value in TEMPORARY_FAILURES || (status.value == 429 && seconds != null)
        if (!temporary) return null
        return LiveRetryException(seconds?.coerceIn(1, MAX_RETRY_AFTER_SECONDS)?.times(1000))
    }

    /** The streamed answer up to its `done`. A stream that ends before it was cut off. */
    private suspend fun HttpResponse.readEvents(
        leaves: Int,
        onLeaf: suspend (index: Int, answer: AnalysisResponse) -> Unit,
    ): LiveConfirmation {
        val lines = bodyAsChannel()
        val results = MutableList(leaves) { NO_ANSWER }
        while (true) {
            val line = lines.readLineStrict(MAX_LINE_BYTES) ?: throw IOException("The live answer was cut off")
            val event = AppJson.decodeFromString(LiveEvent.serializer(), line)
            when (event.event) {
                "leaf" -> if (event.index in results.indices) {
                    val answer = event.result ?: NO_ANSWER
                    results[event.index] = answer
                    onLeaf(event.index, answer.takeIf { it.diagnosticContractViolation() == null } ?: NO_ANSWER)
                }
                "done" -> return LiveConfirmation(true, results, event.frontier)
                "error" -> throw if (event.retry) LiveRetryException() else InvalidAnalysisResponseException("Live check failed")
            }
        }
    }

    /**
     * The batch must match the leaves one to one. A broken answer for one leaf leaves that leaf
     * without an answer and keeps the others, which are already paid for.
     */
    private fun LiveConfirmation.usable(leaves: Int): LiveConfirmation {
        val answers = results.map { if (it.diagnosticContractViolation() == null) it else NO_ANSWER }
        val problem = when {
            results.size != (if (available) leaves else 0) -> "Live confirmation leaf count mismatch"
            available && answers.none { it.available } ->
                results.firstNotNullOfOrNull { it.diagnosticContractViolation() } ?: "Live confirmation without an answer"
            else -> null
        }
        if (problem != null) throw InvalidAnalysisResponseException(problem)
        return copy(results = answers)
    }

    /** The pass's PlantNet lookup for one metadata-free whole-plant JPEG. One per pass id. */
    suspend fun identifyWholePlant(
        jpeg: ByteArray,
        passId: String,
        locale: String,
        payer: String?,
    ): Result<IdentifyResponse> = withContext(Dispatchers.IO) {
        if (jpeg.size !in 1..MAX_FRAME_BYTES) {
            return@withContext Result.failure(IllegalArgumentException("Invalid whole-plant frame size"))
        }
        val requestId = passId.asPassId()
            ?: return@withContext Result.failure(IllegalArgumentException("Invalid live pass id"))
        val image = jpeg.copyOf()
        call(payer) { token ->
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

    /**
     * The session report of an admin's pass, for the people who tune the scan. It holds no photo. The
     * server refuses it from anybody else and keeps one report per pass, however often it is sent.
     */
    suspend fun sendReport(passId: String, report: String): Result<Unit> = withContext(Dispatchers.IO) {
        val requestId = passId.asPassId()
            ?: return@withContext Result.failure(IllegalArgumentException("Invalid live pass id"))
        val admin = payer() ?: return@withContext Result.failure(CommunityRequestException(401))
        call(admin) { token ->
            val response = api.httpClient.post("api/live/report") {
                metered(token, requestId)
                parameter("platform", "android")
                contentType(ContentType.Application.Json)
                setBody(TextContent(report, ContentType.Application.Json))
            }
            response.refusalOrNull()?.let { throw it }
            // The server says so when it has no place for it right now.
            if (!response.protectedBody<LiveReportReceipt>().stored) throw LiveRetryException()
        }
    }

    companion object {
        const val MAX_LEAVES = 8
        const val MAX_VIEWS = 3
        const val MAX_FRAME_BYTES = 1024 * 1024

        /** Far above any answer about one photo. Keeps a broken stream from filling the memory. */
        private const val MAX_LINE_BYTES = 1024L * 1024
        private const val MAX_RETRY_AFTER_SECONDS = 30L
        private val TEMPORARY_FAILURES = setOf(500, 502, 503, 504)
        private val EVENT_STREAM = ContentType("application", "x-ndjson")
        private val NO_ANSWER = AnalysisResponse(available = false)

        /** The server accepts only a UUID as the operation id. */
        private fun String.asPassId(): String? = runCatching { UUID.fromString(this).toString() }.getOrNull()

        private val FRAME_HEADERS = Headers.build {
            append(HttpHeaders.ContentType, "image/jpeg")
            append(HttpHeaders.ContentDisposition, "filename=\"frame.jpg\"")
        }
    }
}
