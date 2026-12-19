package com.plantdiseases.app.data.repository

import android.content.Context
import com.plantdiseases.app.auth.AuthRepository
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
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/** A cached graph can be used only after a fresh, authorized manifest check. */
@Singleton
class LiveModelRepository @Inject constructor(
    private val api: PlantApiClient,
    auth: AuthRepository,
) {
    private val calls = AppApiCalls(auth)
    private val lock = Mutex()

    suspend fun sync(context: Context, inputSize: Int = 320): Result<Boolean> = withContext(Dispatchers.IO) {
        lock.withLock {
            calls.authenticatedAppCall { token ->
                val manifest = api.httpClient.get("api/live/manifest") { bearer(token) }.protectedBody<LiveManifest>()
                val model = manifest.modelFor(inputSize) ?: return@authenticatedAppCall false
                val installed = LiveModelManager.verifiedBundle(context, inputSize)
                if (
                    installed?.bundleSha256 == model.bundleSha256 &&
                    installed.modelSha256 == model.sha256 &&
                    installed.classesSha256 == model.classesSha256 &&
                    installed.version == manifest.version &&
                    installed.modelFile.length() == model.sizeBytes
                ) {
                    return@authenticatedAppCall true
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

    /** Keep the wire size comparable to the verified graph length even behind gzip middleware. */
    internal suspend fun download(
        token: String,
        inputSize: Int,
        expectedBytes: Long,
        install: (InputStream) -> Boolean,
    ): Boolean = api.httpClient.prepareGet("api/live/model") {
        bearer(token)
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
}
