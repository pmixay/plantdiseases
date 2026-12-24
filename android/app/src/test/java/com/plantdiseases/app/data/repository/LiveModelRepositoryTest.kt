package com.plantdiseases.app.data.repository

import android.app.Application
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.InstallationIdProvider
import com.plantdiseases.app.auth.PreparedRefresh
import com.plantdiseases.app.auth.RefreshTokenVault
import com.plantdiseases.app.data.account.AuthProvider
import com.plantdiseases.app.data.remote.PlantApiClient
import com.plantdiseases.app.data.remote.RetryInterceptor
import com.plantdiseases.app.testutil.FakeAccountApi
import com.plantdiseases.app.util.live.LiveModelManager
import java.security.MessageDigest
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okio.Buffer
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Who may fetch the detector, and what a pass can start with when nobody answers. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveModelRepositoryTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private lateinit var server: MockWebServer
    private lateinit var client: PlantApiClient
    private val graph = "a detector graph".encodeToByteArray()

    @Before
    fun setup() {
        server = MockWebServer()
        server.start()
        client = clientOf(server)
    }

    private fun clientOf(server: MockWebServer) =
        PlantApiClient(server.url("/").toString(), retryInterceptor = RetryInterceptor(maxRetries = 0, sleeper = {}))

    @After
    fun teardown() {
        server.shutdown()
    }

    private fun repository(member: Boolean, api: PlantApiClient = client): LiveModelRepository {
        val auth = AuthRepository(FakeAccountApi(), MemoryVault(), FixedInstallation)
        runBlocking {
            if (member) auth.signIn(AuthProvider.YANDEX, "synthetic-provider-token") else auth.restore()
        }
        return LiveModelRepository(api, auth)
    }

    private fun sha(vararg parts: ByteArray): ByteArray =
        MessageDigest.getInstance("SHA-256").apply { parts.forEach { update(it) } }.digest()

    private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }

    /** Sidecar keys are sorted, so its text is already the canonical form the phone hashes. */
    private fun entry(size: Int): String {
        val classes = """{"class_names":["plant_leaf"],"graph_sha256":{"320":"${sha(graph).hex()}","640":"${sha(graph).hex()}"},""" +
            """"inference":{"layout":"NHWC","normalize_mean":[0.0,0.0,0.0],"normalize_std":[1.0,1.0,1.0],""" +
            """"output_semantics":"boxes_cxcywh_score_pixels"},"model_family":"live_detector","model_version":"2.7.6",""" +
            """"training":{"img_size":$size}}"""
        val classesSha = sha(classes.encodeToByteArray())
        val bundleSha = sha("plantvision-live-detector-v1\u0000".encodeToByteArray(), sha(graph), classesSha)
        return """"$size":{"sha256":"${sha(graph).hex()}","size_bytes":${graph.size},"filename":"detector_$size.tflite",""" +
            """"classes_sha256":"${classesSha.hex()}","bundle_sha256":"${bundleSha.hex()}","classes":$classes}"""
    }

    private fun answerManifest(tuning: String = "") {
        server.enqueue(
            MockResponse().setHeader("Content-Type", "application/json").setBody(
                """{"available":true,"bundle_schema_version":1,"version":"2.7.6","models":{${entry(320)},${entry(640)}}$tuning}""",
            ),
        )
    }

    private fun answerGraph() {
        server.enqueue(
            MockResponse().setHeader("Content-Type", "application/octet-stream").setBody(Buffer().write(graph)),
        )
    }

    @Test
    fun aGuestInstallsTheDetectorOnceAndThenStartsWithoutTheNetwork() = runBlocking {
        val guest = repository(member = false)
        assertThat(guest.installed(context)).isFalse()
        answerManifest(""","tuning":{"track_temperature":1.5}""")
        answerGraph()
        assertThat(guest.sync(context).getOrThrow()).isTrue()
        assertThat(server.takeRequest().path).isEqualTo("/api/live/manifest")
        val download = server.takeRequest()
        assertThat(download.path).isEqualTo("/api/live/model?size=320")
        assertThat(download.getHeader("Authorization")).isNull()
        assertThat(LiveModelManager.trackTemperature(context)).isEqualTo(1.5f)
        answerManifest()
        assertThat(guest.sync(context).getOrThrow()).isTrue()
        assertThat(server.requestCount).isEqualTo(3)
        // The server took the setting back.
        assertThat(LiveModelManager.trackTemperature(context)).isEqualTo(1f)

        val gone = MockWebServer().apply { start() }
        val offline = repository(member = false, clientOf(gone))
        gone.shutdown()
        assertThat(LiveModelRepository.notAllowed(checkNotNull(offline.sync(context).exceptionOrNull()))).isFalse()
        assertThat(offline.installed(context)).isTrue()
        assertThat(offline.installed(context, 640)).isFalse()
        val file = checkNotNull(LiveModelManager.verifiedBundle(context, 320)).modelFile
        file.writeBytes("a changed graph!".encodeToByteArray())
        assertThat(offline.installed(context)).isFalse()
    }

    @Test
    fun aMemberAsksWithTheAccount() = runBlocking {
        answerManifest()
        answerGraph()
        assertThat(repository(member = true).sync(context, 640).getOrThrow()).isTrue()
        repeat(2) { assertThat(server.takeRequest().getHeader("Authorization")).isEqualTo("Bearer access-1") }
    }

    @Test
    fun aClosedLiveScanIsARefusalAndABusyServerIsNot() = runBlocking {
        for ((code, refused) in listOf(401 to true, 403 to true, 500 to false, 404 to false)) {
            server.enqueue(MockResponse().setResponseCode(code).setBody("{}"))
            val error = checkNotNull(repository(member = false).sync(context).exceptionOrNull())
            assertThat(LiveModelRepository.notAllowed(error)).isEqualTo(refused)
        }
        server.enqueue(MockResponse().setResponseCode(403).setBody("{}"))
        val member = checkNotNull(repository(member = true).sync(context).exceptionOrNull())
        assertThat(LiveModelRepository.notAllowed(member)).isTrue()
    }

    @Test
    fun aServerWithoutADetectorIsNoFailure() = runBlocking {
        server.enqueue(MockResponse().setHeader("Content-Type", "application/json").setBody("""{"available":false}"""))
        assertThat(repository(member = false).sync(context).getOrThrow()).isFalse()
        assertThat(server.requestCount).isEqualTo(1)
    }

    private class MemoryVault : RefreshTokenVault {
        private var token: String? = null

        override fun read(): String? = token

        override fun prepareRefresh(): PreparedRefresh? =
            token?.let { PreparedRefresh(it, "00000000-0000-4000-8000-000000000010") }

        override fun write(token: String) {
            this.token = token
        }

        override fun clear() {
            token = null
        }
    }

    private object FixedInstallation : InstallationIdProvider {
        override fun get(): String = "00000000-0000-4000-8000-000000000099"

        override fun rotate() = Unit
    }
}
