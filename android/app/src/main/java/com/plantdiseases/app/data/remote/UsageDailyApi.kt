package com.plantdiseases.app.data.remote

import com.plantdiseases.app.data.model.UsageDailyRequest
import com.plantdiseases.app.data.model.UsageDailyResponse
import io.ktor.client.call.body
import io.ktor.client.request.post
import io.ktor.client.request.setBody
import io.ktor.http.ContentType
import io.ktor.http.contentType
import io.ktor.http.isSuccess
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.IOException

/** How the server answered one daily usage report. */
enum class UsageDailyResult {
    /** 2xx with `ok = true`: the report counts as delivered. */
    ACCEPTED,

    /** Offline, timeout, 408, 429 or 5xx: worth retrying later. */
    RETRY,

    /** Any other answer: retrying the same report would not help. */
    REJECTED,
}

/** Sends the anonymous daily usage report. A seam for tests. */
fun interface UsageDailyApi {
    suspend fun postDaily(body: UsageDailyRequest): UsageDailyResult
}

/**
 * POST /api/usage/daily over the app API client (docs/USAGE_METRICS.md
 * section 2). No Authorization header is ever attached: the report is
 * anonymous whether or not the user is signed in. The client adds only the
 * User-Agent and the X-App-Version header.
 */
class PlantApiUsageDailyApi(private val apiClient: PlantApiClient) : UsageDailyApi {

    override suspend fun postDaily(body: UsageDailyRequest): UsageDailyResult = withContext(Dispatchers.IO) {
        try {
            val response = apiClient.httpClient.post("api/usage/daily") {
                contentType(ContentType.Application.Json)
                setBody(body)
            }
            val status = response.status.value
            when {
                response.status.isSuccess() -> {
                    val parsed = runCatching { response.body<UsageDailyResponse>() }.getOrNull()
                    if (parsed?.ok == true) UsageDailyResult.ACCEPTED else UsageDailyResult.REJECTED
                }
                status == HTTP_REQUEST_TIMEOUT || status == HTTP_TOO_MANY_REQUESTS -> UsageDailyResult.RETRY
                status >= HTTP_SERVER_ERROR -> UsageDailyResult.RETRY
                else -> UsageDailyResult.REJECTED
            }
        } catch (failure: CancellationException) {
            throw failure
        } catch (_: IOException) {
            UsageDailyResult.RETRY
        } catch (_: Exception) {
            UsageDailyResult.REJECTED
        }
    }

    private companion object {
        const val HTTP_REQUEST_TIMEOUT = 408
        const val HTTP_TOO_MANY_REQUESTS = 429
        const val HTTP_SERVER_ERROR = 500
    }
}
