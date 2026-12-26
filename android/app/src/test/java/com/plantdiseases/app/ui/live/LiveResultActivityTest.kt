package com.plantdiseases.app.ui.live

import android.content.Context
import android.content.DialogInterface
import android.os.Looper
import android.view.ViewGroup
import androidx.appcompat.app.AlertDialog
import androidx.core.view.children
import androidx.core.view.isVisible
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.remote.PlantApiClient
import com.plantdiseases.app.data.repository.LiveScanRepository
import com.plantdiseases.app.databinding.ActivityLiveResultBinding
import com.plantdiseases.app.databinding.LiveResultRowBinding
import com.plantdiseases.app.testutil.awaitOnMainLooper
import com.plantdiseases.app.testutil.signedInAuth
import com.plantdiseases.app.util.ModelFamilyPrefs
import com.plantdiseases.app.util.live.EvidenceLedger
import com.plantdiseases.app.util.live.LiveCandidates
import com.plantdiseases.app.util.live.LiveProblem
import com.plantdiseases.app.util.live.LiveResultSession
import com.plantdiseases.app.util.live.LiveReview
import com.plantdiseases.app.util.live.LiveSessionHolder
import com.plantdiseases.app.util.live.LiveSessionReport
import com.plantdiseases.app.util.live.Quality
import com.plantdiseases.app.util.live.ReviewStage
import com.plantdiseases.app.util.live.liveAnswer
import com.plantdiseases.app.util.live.liveScanEntity
import com.plantdiseases.app.util.live.liveScanLeaf
import com.plantdiseases.app.util.live.resultBox
import java.time.Duration
import java.util.UUID
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowDialog

/** Boots the real Hilt graph, which the page injects from. Nothing is sent: the checks here are played by the test. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class LiveResultActivityTest {
    private val pests = liveAnswer("pests", 0.9f).copy(diseaseName = "Pests")
    private val healthy = liveAnswer("healthy")
    private var passId = UUID.randomUUID().toString()
    private lateinit var screen: ActivityController<LiveResultActivity>
    private lateinit var activity: LiveResultActivity

    @After
    fun tearDown() {
        LiveSessionHolder.find(passId)?.let(LiveSessionHolder::close)
    }

    private fun launch(id: String, plantId: Long? = null): LiveResultActivity {
        val intent = LiveResultActivity.intent(ApplicationProvider.getApplicationContext<Context>(), id, plantId)
        screen = Robolectric.buildActivity(LiveResultActivity::class.java, intent).create().start()
        return screen.get()
    }

    /** A pass with two leaves in memory, as the camera hands it over. */
    private fun publish(): LiveResultSession {
        val candidates = LiveCandidates()
        for (id in 1..2) {
            val ledger = EvidenceLedger()
            val time = 100L + id
            ledger.observe(time, mapOf("healthy" to 0.1f, "pests" to 0.9f), Quality(320, 200.0, 0.5f), false)
            candidates.offer(id, ledger, time, resultBox, byteArrayOf(id.toByte()))
        }
        val review = LiveReview(LiveSessionReport("test", 500L, 3, 5.0, 0, covered = true), candidates)
        passId = review.passId
        LiveSessionHolder.publish(review, null)
        return requireNotNull(LiveSessionHolder.find(passId))
    }

    private fun open(plantId: Long? = null): ActivityLiveResultBinding {
        activity = launch(passId, plantId)
        return ActivityLiveResultBinding.bind(activity.findViewById<ViewGroup>(android.R.id.content).getChildAt(0))
    }

    private fun ActivityLiveResultBinding.rows() =
        plantPage.leaves.children.map { LiveResultRowBinding.bind(it).rowTitle.text.toString() }.toList()

    @Test
    fun theVerdictAndItsWaysOnAppearOnlyWhenTheCheckHasEnded() {
        val session = publish()
        session.review.begin()
        session.stage.value = ReviewStage.CHECKING

        val page = open()
        awaitOnMainLooper { page.plantPage.waitingCard.isVisible }
        assertThat(page.plantPage.leavesCard.isVisible).isFalse()
        assertThat(page.plantPage.actions.isVisible).isFalse()
        assertThat(page.plantPage.plan.isVisible).isFalse()
        assertThat(page.bottomBar.isVisible).isFalse()

        assertThat(session.merge(LiveConfirmation(true, listOf(pests, healthy)))).isTrue()
        awaitOnMainLooper { page.plantPage.status.finding.text.toString() == "Checked 2 of 2" }
        assertThat(page.plantPage.leavesCard.isVisible).isTrue()
        assertThat(page.rows().first()).isEqualTo("Leaf 1, Pests")
        assertThat(page.plantPage.actions.isVisible).isFalse()
        assertThat(page.bottomBar.isVisible).isFalse()

        session.stage.value = ReviewStage.DONE
        awaitOnMainLooper { page.plantPage.status.finding.text.toString() == "Pests" }
        assertThat(page.plantPage.waitingCard.isVisible).isFalse()
        assertThat(page.rows())
            .containsExactly("Leaf 1, Pests", "Leaf 2, " + activity.getString(R.string.status_healthy))
            .inOrder()
        assertThat(page.plantPage.askDoctor.isVisible).isTrue()
        // Only a stored scan can belong to a plant.
        assertThat(page.plantPage.addToGarden.isVisible).isFalse()
        assertThat(page.bottomBar.isVisible).isTrue()
    }

    @Test
    fun aSavedScanKnowsItsPlantAndComparesItselfWithTheScanBeforeIt() {
        val leaves = listOf(liveScanLeaf(1, resultBox, pests, true), liveScanLeaf(2, resultBox, healthy, true))
        // Finds no scan with this id and closes. It lends the test the app's own store and garden.
        val app = launch("none")
        runBlocking {
            val plant = app.plants.savePlant(name = "Fred", species = null)
            for ((id, time) in listOf(UUID.randomUUID().toString() to 1_000L, passId to 2_000L)) {
                val scan = liveScanEntity(id, leaves, null, time, plantId = plant)
                assertThat(app.store.save(scan, null, leaves.map { { byteArrayOf(1) } })).isTrue()
            }
        }
        val page = open()
        awaitOnMainLooper { page.plantPage.status.facts.isVisible }
        assertThat(page.plantPage.status.finding.text.toString()).isEqualTo("Pests")
        assertThat(page.plantPage.addToGarden.text.toString()).isEqualTo(activity.getString(R.string.added_to_garden))
        assertThat(page.plantPage.status.facts.text.toString()).startsWith("Affected leaves: 1 of 2. On ")

        page.plantPage.leaves.getChildAt(1).performClick()
        assertThat(page.leafPage.root.isVisible).isTrue()
        assertThat(page.toolbar.title.toString()).isEqualTo("Leaf 2 of 2")
    }

    /** Only the page's own link counts: from the list of all scans the next one may be of another plant. */
    @Test
    fun aNewScanStaysWithThePlantWhosePageThisOneCameFrom() {
        val leaves = listOf(liveScanLeaf(1, resultBox, pests, true))
        val app = launch("none")
        ModelFamilyPrefs.setLiveScanOpen(app, true)
        val plant = runBlocking {
            app.plants.savePlant(name = "Fred", species = null).also { plant ->
                val scan = liveScanEntity(passId, leaves, null, 1_000L, plantId = plant)
                assertThat(app.store.save(scan, null, leaves.map { { byteArrayOf(1) } })).isTrue()
            }
        }
        for (from in listOf(plant, null)) {
            // The pass is no longer in memory, as after Android took the first page away.
            val page = open(from)
            screen.resume()
            awaitOnMainLooper { page.newScan.isVisible }
            page.newScan.performClick()
            val next = shadowOf(activity).nextStartedActivity
            assertThat(next.component?.className).isEqualTo(LiveScanActivity::class.java.name)
            assertThat(next.hasExtra(LiveScanActivity.EXTRA_PLANT_ID)).isEqualTo(from != null)
            assertThat(next.getLongExtra(LiveScanActivity.EXTRA_PLANT_ID, -1)).isEqualTo(from ?: -1L)
        }
    }

    private fun busyServer() = MockWebServer().apply {
        dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest) = MockResponse().setResponseCode(503).setBody("{}")
        }
    }

    /** The server keeps a paid pass for a while, so the photos and answers here are worth a question. */
    @Test
    fun aCheckThatCanStillBeFinishedIsNotThrownAwayByOneBack() {
        val server = busyServer()
        try {
            val session = publish()
            val auth = signedInAuth().also { runBlocking { it.logout() } }
            val online = MutableStateFlow(true)
            val api = LiveScanRepository(PlantApiClient(server.url("/").toString()), auth, online)
            session.start(api, launch("none").store, "en")
            awaitOnMainLooper(10_000L) {
                // Also lets the pauses between two attempts pass.
                shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(250))
                session.stage.value == ReviewStage.DONE
            }
            assertThat(session.problem).isEqualTo(LiveProblem.BUSY)

            val page = open()
            activity.liveScans = api
            screen.resume()
            awaitOnMainLooper { page.nextStep.text.toString() == activity.getString(R.string.live_scan_send_again) }
            activity.onBackPressedDispatcher.onBackPressed()
            val question = ShadowDialog.getLatestDialog() as AlertDialog
            assertThat(question.isShowing).isTrue()
            assertThat(activity.isFinishing).isFalse()

            // Losing the network changes the page behind the question and not the question.
            online.value = false
            val waiting = activity.getString(R.string.live_scan_wait_network)
            awaitOnMainLooper { page.plantPage.status.summary.text.toString() == waiting }
            assertThat(question.isShowing).isTrue()

            question.getButton(DialogInterface.BUTTON_NEGATIVE).performClick()
            awaitOnMainLooper { !question.isShowing }
            assertThat(session.stage.value.running).isTrue()
            assertThat(LiveSessionHolder.find(passId)).isSameInstanceAs(session)

            activity.onBackPressedDispatcher.onBackPressed()
            val again = ShadowDialog.getLatestDialog() as AlertDialog
            assertThat(again).isNotSameInstanceAs(question)
            again.getButton(DialogInterface.BUTTON_POSITIVE).performClick()
            awaitOnMainLooper { activity.isFinishing }
            assertThat(LiveSessionHolder.find(passId)).isNull()
        } finally {
            server.shutdown()
        }
    }
}
