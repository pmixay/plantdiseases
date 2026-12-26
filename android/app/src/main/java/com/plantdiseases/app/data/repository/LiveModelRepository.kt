package com.plantdiseases.app.data.repository

import android.content.Context
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.account.AccountApiException
import com.plantdiseases.app.data.model.LiveManifest
import com.plantdiseases.app.data.model.LiveModelGraph
import com.plantdiseases.app.data.remote.PlantApiClient
import com.plantdiseases.app.util.AquaModelManager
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
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Input [sizes] whose graph passed this scan's manifest check, ready for `LeafDetector.create`, and
 * the server's correction for `EvidenceLedger`. [views] is how many photos of one leaf it judges.
 */
internal data class LiveModels(val sizes: Set<Int>, val trackTemperature: Float = 1f, val views: Int = 1)

/**
 * Gets the live models ready while the camera starts. A cached graph can be used only after a
 * fresh, authorised manifest check, so every scan asks once, for both sizes.
 *
 * The work belongs to this object and not to the screen. A download goes on when the screen is
 * rotated or closed, and a second caller joins it instead of starting over.
 */
@Singleton
class LiveModelRepository @Inject constructor(
    private val api: PlantApiClient,
    private val auth: AuthRepository,
    private val scans: ScanRepository,
) {
    private class Preparation(val owner: String?) {
        /** Done with the first usable graph, or when there will be none. */
        val first = CompletableDeferred<Unit>()

        @Volatile
        var sizes: Set<Int> = emptySet()

        @Volatile
        var trackTemperature = 1f

        @Volatile
        var views = 1

        var work: List<Job> = emptyList()

        fun ready(size: Int) {
            sizes = sizes + size
            first.complete(Unit)
        }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** Runs of two accounts must not write the same files at once. */
    private val files = Mutex()
    private var current: Preparation? = null

    /**
     * The graphs this scan may open, or null when the server has none for this person or nothing is
     * usable. It asks with the account when there is one that can be checked, otherwise as a guest.
     * Never call it before showing the camera. With one graph ready it waits only a little for the
     * rest, and what is still downloading then serves the next scan.
     */
    internal suspend fun prepare(context: Context): LiveModels? = withContext(Dispatchers.IO) {
        auth.restoreIfUnavailable()
        val account = auth.state.first { it != AuthState.Restoring } as? AuthState.Authenticated
        val run = join(context.applicationContext, account?.session?.sessionId)
        run.first.await()
        withTimeoutOrNull(REST_WAIT_MS) { run.work.joinAll() }
        run.sizes.takeIf { it.isNotEmpty() }?.let { LiveModels(it, run.trackTemperature, run.views) }
    }

    @Synchronized
    private fun join(context: Context, owner: String?): Preparation {
        current?.takeIf { it.owner == owner && it.work.any(Job::isActive) }?.let { return it }
        val run = Preparation(owner)
        val graphs = scope.launch {
            try {
                files.withLock { checkGraphs(context, run) }
            } finally {
                run.first.complete(Unit)
            }
        }
        val classifier = scope.launch { scans.syncAquaModel(context) }
        // An installed leaf classifier is good enough for this scan, and its update serves the next
        // one. Without any classifier no leaf can be collected, so only then is it worth waiting for.
        run.work = if (AquaModelManager.isInstalled(context)) listOf(graphs) else listOf(graphs, classifier)
        current = run
        return run
    }

    private suspend fun checkGraphs(context: Context, run: Preparation) {
        call(run.owner) { token ->
            val manifest = api.httpClient.get("api/live/manifest") { token?.let { bearer(it) } }.protectedBody<LiveManifest>()
            run.trackTemperature = manifest.trackTemperature
            run.views = manifest.views
            val graphs = SIZES.mapNotNull { size -> manifest.modelFor(size)?.let { size to it } }
            val (ready, missing) = graphs.partition { (size, graph) -> isCurrent(context, size, graph, manifest.version) }
            ready.forEach { (size, _) -> run.ready(size) }
            for ((size, graph) in missing) {
                if (fetch(context, token, size, graph, manifest.version)) run.ready(size)
            }
        }
    }

    /** Whatever fails leaves the run without a graph. A new sign-in never inherits this one. */
    private suspend fun call(owner: String?, request: suspend (token: String?) -> Unit) {
        if (owner != null) {
            auth.authenticatedCall(owner) { token -> request(token) }
            return
        }
        try {
            request(null)
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            return
        }
    }

    private fun isCurrent(context: Context, size: Int, graph: LiveModelGraph, version: String): Boolean {
        val installed = LiveModelManager.verifiedBundle(context, size) ?: return false
        return installed.bundleSha256 == graph.bundleSha256 &&
            installed.modelSha256 == graph.sha256 &&
            installed.classesSha256 == graph.classesSha256 &&
            installed.version == version &&
            installed.modelFile.length() == graph.sizeBytes
    }

    /** A failed size must not take the other one with it. Only an expired token goes back for a refresh. */
    private suspend fun fetch(
        context: Context,
        token: String?,
        size: Int,
        graph: LiveModelGraph,
        version: String,
    ): Boolean = try {
        // On a full phone the same megabytes would otherwise be downloaded and dropped at every start.
        LiveModelManager.makeRoom(context, graph.sizeBytes) &&
            download(token, size, graph.sizeBytes) { body ->
                LiveModelManager.install(
                    context,
                    size,
                    body,
                    graph.sha256,
                    graph.classesSha256,
                    graph.bundleSha256,
                    version,
                    graph.classes,
                )
            }
    } catch (error: CancellationException) {
        throw error
    } catch (error: AccountApiException) {
        throw error
    } catch (_: Exception) {
        false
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

    private companion object {
        // The small graph is enough to start a scan on any phone, so it is fetched first.
        val SIZES = listOf(320, 640)
        const val REST_WAIT_MS = 10_000L
    }
}
