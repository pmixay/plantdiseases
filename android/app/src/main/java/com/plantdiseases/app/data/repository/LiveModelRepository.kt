package com.plantdiseases.app.data.repository

import android.content.Context
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.auth.AuthenticationRequiredException
import com.plantdiseases.app.data.account.AccountApiException
import com.plantdiseases.app.data.model.LiveManifest
import com.plantdiseases.app.data.remote.PlantApiClient
import com.plantdiseases.app.util.live.LiveModelManager
import io.ktor.client.request.get
import io.ktor.client.request.header
import io.ktor.client.request.parameter
import io.ktor.client.request.prepareGet
import io.ktor.client.statement.bodyAsChannel
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.contentLength
import io.ktor.http.contentType
import io.ktor.utils.io.jvm.javaio.toInputStream
import java.io.InputStream
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * The detector graphs on the phone. A pass starts from an installed graph that still matches its
 * hash, without the network. [sync] then checks the manifest and serves the next pass.
 */
@Singleton
class LiveModelRepository @Inject constructor(
    private val api: PlantApiClient,
    private val auth: AuthRepository,
) {
    private val calls = AppApiCalls(auth)
    private val lock = Mutex()

    /** Whether a verified graph is on the phone. It reads the whole file, so ask once per pass. */
    suspend fun installed(context: Context, inputSize: Int = 320): Boolean = withContext(Dispatchers.IO) {
        LiveModelManager.verifiedBundle(context, inputSize) != null
    }

    /** Install what the manifest offers. False: nothing to offer. A failure may be [notAllowed]. */
    suspend fun sync(context: Context, inputSize: Int = 320): Result<Boolean> = withContext(Dispatchers.IO) {
        lock.withLock {
            call { token ->
                val manifest = api.httpClient.get("api/live/manifest") { token?.let { bearer(it) } }
                    .protectedBody<LiveManifest>()
                val model = manifest.modelFor(inputSize) ?: return@call false
                LiveModelManager.saveTrackTemperature(context, manifest.trackTemperature)
                val installed = LiveModelManager.verifiedBundle(context, inputSize)
                if (
                    installed?.bundleSha256 == model.bundleSha256 &&
                    installed.modelSha256 == model.sha256 &&
                    installed.classesSha256 == model.classesSha256 &&
                    installed.version == manifest.version &&
                    installed.modelFile.length() == model.sizeBytes
                ) {
                    return@call true
                }
                download(token, inputSize, model.sizeBytes) { body ->
                    LiveModelManager.install(
                        context,
                        inputSize,
                        body,
                        model.sha256,
                        model.classesSha256,
                        model.bundleSha256,
                        manifest.version,
                        model.classes,
                    )
                }
            }
        }
    }

    /** As the metered photo calls do it: with the account when there is one, otherwise as a guest. */
    private suspend fun <T> call(block: suspend (token: String?) -> T): Result<T> {
        if (auth.state.value is AuthState.Authenticated) return calls.authenticatedAppCall(block)
        return try {
            Result.success(block(null))
        } catch (failure: CancellationException) {
            throw failure
        } catch (failure: Exception) {
            Result.failure(failure)
        }
    }

    /** Keep the wire size comparable to the verified graph length even behind gzip middleware. */
    internal suspend fun download(
        token: String?,
        inputSize: Int,
        expectedBytes: Long,
        install: (InputStream) -> Boolean,
    ): Boolean = api.httpClient.prepareGet("api/live/model") {
        token?.let { bearer(it) }
        header(HttpHeaders.AcceptEncoding, "identity")
        parameter("size", inputSize)
    }.execute { response ->
        response.requireProtectedSuccess()
        if (
            response.contentType()?.withoutParameters() != ContentType.Application.OctetStream ||
            response.contentLength() != expectedBytes
        ) {
            return@execute false
        }
        response.bodyAsChannel().toInputStream().use(install)
    }

    companion object {
        /** The server keeps the live scan closed for this person. Another try does not help. */
        fun notAllowed(error: Throwable): Boolean = when (error) {
            is AuthenticationRequiredException -> true
            is AccountApiException -> error.statusCode == 401 || error.statusCode == 403
            is CommunityRequestException -> error.statusCode == 401 || error.statusCode == 403
            else -> false
        }
    }
}
