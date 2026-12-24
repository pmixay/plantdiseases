package com.plantdiseases.app.data.repository

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.data.remote.PlantApiClient
import com.plantdiseases.app.testutil.FakeScanDao
import com.plantdiseases.app.testutil.signedInAuth
import java.security.MessageDigest
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The model check of one scan against a local server, with real installs of small stand-in files. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveModelRepositoryTest {
    private val context = ApplicationProvider.getApplicationContext<Application>()
    private val server = MockWebServer()
    private val live = ConcurrentLinkedQueue<String>()
    private val tokens = ConcurrentLinkedQueue<String>()
    private val graphs = mapOf(320 to "small graph", 640 to "large graph")
    private lateinit var client: PlantApiClient

    @Volatile
    private var manifest = json(manifestBody())

    @Volatile
    private var broken: Int? = null

    @Before
    fun setup() {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path.orEmpty()
                if (path.startsWith("/api/live/")) {
                    live += path.removePrefix("/api/live/")
                    tokens += request.getHeader("Authorization").orEmpty()
                }
                return when {
                    path == "/api/live/manifest" -> manifest
                    path.startsWith("/api/live/model") -> graph(path.substringAfter("size=").toInt())
                    // Also the Aqua check, which has nothing to offer here.
                    else -> MockResponse().setResponseCode(404)
                }
            }
        }
        server.start()
        client = PlantApiClient(server.url("/").toString())
    }

    @After
    fun teardown() {
        server.shutdown()
    }

    private fun repository(auth: AuthRepository = signedInAuth()) =
        LiveModelRepository(client, auth, ScanRepository(FakeScanDao(), client))

    private fun json(body: String) = MockResponse().setHeader("Content-Type", "application/json").setBody(body)

    private fun graph(size: Int): MockResponse =
        if (size == broken) {
            json("{}")
        } else {
            MockResponse().setHeader("Content-Type", "application/octet-stream").setBody(graphs.getValue(size))
        }

    private fun sha(vararg parts: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256")
        parts.forEach(digest::update)
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun bytes(hex: String) = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()

    private fun manifestBody(tuning: String = ""): String {
        val shas = graphs.mapValues { (_, graph) -> sha(graph.toByteArray()) }
        val models = graphs.entries.joinToString(",") { (size, graph) ->
            // The digest covers sorted keys without spaces, so the text is written that way.
            val classes = """{"class_names":["plant_leaf"],""" +
                """"graph_sha256":{"320":"${shas[320]}","640":"${shas[640]}"},""" +
                """"inference":{"layout":"NHWC","normalize_mean":[0.0,0.0,0.0],"normalize_std":[1.0,1.0,1.0],""" +
                """"output_semantics":"boxes_cxcywh_score_pixels"},""" +
                """"model_family":"live_detector","model_version":"1","training":{"img_size":$size}}"""
            val classesSha = sha(classes.toByteArray())
            val bundle = sha(
                "plantvision-live-detector-v1\u0000".toByteArray(),
                bytes(shas.getValue(size)),
                bytes(classesSha),
            )
            """"$size":{"sha256":"${shas[size]}","size_bytes":${graph.length},"filename":"detector_$size.tflite",
                "classes_sha256":"$classesSha","bundle_sha256":"$bundle","classes":$classes}"""
        }
        return """{"available":true,"version":"1","bundle_schema_version":1$tuning,"models":{$models}}"""
    }

    @Test
    fun oneManifestRequestServesBothSizesAndTheNextScanDownloadsNothing() {
        val models = repository()
        assertThat(runBlocking { models.prepare(context) }?.sizes).containsExactly(320, 640)
        assertThat(live).containsExactly("manifest", "model?size=320", "model?size=640").inOrder()
        live.clear()
        assertThat(runBlocking { models.prepare(context) }?.sizes).containsExactly(320, 640)
        assertThat(live).containsExactly("manifest")
    }

    @Test
    fun aBrokenGraphDoesNotTakeTheOtherOneWithIt() {
        broken = 320
        assertThat(runBlocking { repository().prepare(context) }?.sizes).containsExactly(640)
    }

    @Test
    fun twoCallersShareOneCheckAndOneDownload() {
        manifest = json(manifestBody()).setHeadersDelay(500, TimeUnit.MILLISECONDS)
        val models = repository()
        val results = runBlocking {
            List(2) { async(Dispatchers.Default) { models.prepare(context) } }.awaitAll()
        }
        assertThat(results.map { it?.sizes }).containsExactly(setOf(320, 640), setOf(320, 640))
        assertThat(live).containsExactly("manifest", "model?size=320", "model?size=640")
    }

    @Test
    fun anInstalledGraphStaysClosedWithoutAFreshPermission() {
        val auth = signedInAuth()
        val models = repository(auth)
        assertThat(runBlocking { models.prepare(context) }).isNotNull()
        manifest = json("""{"available":false}""")
        assertThat(runBlocking { models.prepare(context) }).isNull()
        manifest = MockResponse().setResponseCode(403)
        assertThat(runBlocking { models.prepare(context) }).isNull()
        live.clear()
        tokens.clear()
        runBlocking { auth.logout() }
        assertThat(runBlocking { models.prepare(context) }).isNull()
        // Nobody is signed in now, so the phone asks as a guest and is refused.
        assertThat(live).containsExactly("manifest")
        assertThat(tokens).containsExactly("")
    }

    @Test
    fun aGuestGetsTheModelsOfAnOpenServerWithoutAToken() {
        val auth = signedInAuth()
        runBlocking { auth.logout() }
        assertThat(runBlocking { repository(auth).prepare(context) }?.sizes).containsExactly(320, 640)
        assertThat(tokens).containsExactly("", "", "")
        tokens.clear()
        assertThat(runBlocking { repository().prepare(context) }?.sizes).containsExactly(320, 640)
        assertThat(tokens).containsExactly("Bearer access-1")
    }

    @Test
    fun theTrackTemperatureOfTheManifestComesWithTheModels() {
        assertThat(runBlocking { repository().prepare(context) }?.trackTemperature).isEqualTo(1f)
        manifest = json(manifestBody(""","tuning":{"track_temperature":1.5}"""))
        assertThat(runBlocking { repository().prepare(context) }?.trackTemperature).isEqualTo(1.5f)
    }
}
