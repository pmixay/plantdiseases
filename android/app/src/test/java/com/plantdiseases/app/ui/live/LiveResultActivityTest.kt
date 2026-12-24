package com.plantdiseases.app.ui.live

import android.content.Context
import android.view.ViewGroup
import androidx.core.view.children
import androidx.core.view.isVisible
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.data.model.IdentifyResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.repository.LiveRetryException
import com.plantdiseases.app.data.repository.LiveUpdate
import com.plantdiseases.app.data.repository.LiveUploads
import com.plantdiseases.app.data.repository.MeteredFeature
import com.plantdiseases.app.data.repository.QuotaExhaustedException
import com.plantdiseases.app.databinding.ActivityLiveResultBinding
import com.plantdiseases.app.databinding.LiveResultRowBinding
import com.plantdiseases.app.testutil.awaitOnMainLooper
import com.plantdiseases.app.ui.account.AccountActivity
import com.plantdiseases.app.util.live.EvidenceLedger
import com.plantdiseases.app.util.live.LiveCandidates
import com.plantdiseases.app.util.live.LiveReview
import com.plantdiseases.app.util.live.LiveSessionHolder
import com.plantdiseases.app.util.live.LiveSessionReport
import com.plantdiseases.app.util.live.Quality
import com.plantdiseases.app.util.live.liveAnswer
import com.plantdiseases.app.util.live.liveLeafView
import com.plantdiseases.app.util.live.liveScanEntity
import com.plantdiseases.app.util.live.liveScanLeaf
import com.plantdiseases.app.util.live.resultBox
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowDialog

/**
 * The page over a pass whose server answers come from the test, and over a saved scan. Boots the
 * real Hilt graph, which the activity injects from. Nothing is sent: a pass is started here, with
 * [FakeUploads], before the page could start it.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class LiveResultActivityTest {
    private val pests = liveAnswer("pests", 0.9f).copy(diseaseName = "Pests")
    private val healthy = liveAnswer("healthy")
    private val answers = LiveConfirmation(true, listOf(pests, healthy))
    private val uploads = FakeUploads()

    /** Finds no scan with this id and closes. It lends the tests the app's own store and garden. */
    private val app = launch("none")
    private lateinit var activity: LiveResultActivity
    private var passId = ""

    @After
    fun tearDown() {
        LiveSessionHolder.find(passId)?.let(LiveSessionHolder::close)
    }

    private fun launch(id: String): LiveResultActivity {
        val intent = LiveResultActivity.intent(ApplicationProvider.getApplicationContext<Context>(), id)
        return Robolectric.buildActivity(LiveResultActivity::class.java, intent).setup().get()
    }

    private fun open(id: String): ActivityLiveResultBinding {
        activity = launch(id)
        return ActivityLiveResultBinding.bind(activity.findViewById<ViewGroup>(android.R.id.content).getChildAt(0))
    }

    /** A guest's pass over two leaves, already on its way to the server that [script] plays. */
    private fun openPass(script: Script): ActivityLiveResultBinding {
        uploads.script = script
        val candidates = LiveCandidates()
        for (id in 1..2) {
            val ledger = EvidenceLedger()
            val time = 100L + id
            ledger.observe(time, mapOf("healthy" to 0.1f, "pests" to 0.9f), Quality(320, 200.0, 0.5f), false)
            candidates.offer(id, ledger, time, resultBox, byteArrayOf(id.toByte()))
        }
        val review = LiveReview(LiveSessionReport("test", 500L, 3, 5.0, 0), candidates)
        passId = review.passId
        LiveSessionHolder.publish(review, owner = null)
        requireNotNull(LiveSessionHolder.find(passId)).start(uploads, app.store, "en")
        return open(passId)
    }

    private fun ActivityLiveResultBinding.finding() = plantPage.status.finding.text.toString()

    private fun ActivityLiveResultBinding.rows() =
        plantPage.leaves.children.map { LiveResultRowBinding.bind(it).rowTitle.text.toString() }.toList()

    @Test
    fun theRowsFillInAndTheVerdictComesWithTheLastLeaf() {
        val last = CompletableDeferred<Unit>()
        val page = openPass { update ->
            update(LiveUpdate.Accepted)
            update(LiveUpdate.Leaf(0, pests))
            last.await()
            Result.success(answers)
        }
        awaitOnMainLooper { page.finding() == "Checked 1 of 2" }
        assertThat(page.rows()).containsExactly("Leaf 1, Pests", "Leaf 2, Checking").inOrder()
        assertThat(page.plantPage.plan.isVisible).isFalse()
        assertThat(page.plantPage.actions.isVisible).isFalse()
        assertThat(page.bottomBar.isVisible).isFalse()

        last.complete(Unit)
        awaitOnMainLooper { page.finding() == "Pests" }
        assertThat(page.rows().last()).isEqualTo("Leaf 2, " + activity.getString(R.string.status_healthy))
        assertThat(page.plantPage.askDoctor.isVisible).isTrue()
        assertThat(page.bottomBar.isVisible).isTrue()
        // The scan can be put in the garden once it is stored.
        awaitOnMainLooper { page.plantPage.addToGarden.isVisible }
        assertThat(page.plantPage.addToGarden.text.toString()).isEqualTo(activity.getString(R.string.add_to_garden))
        assertThat(page.plantPage.status.summary.text.toString()).startsWith("Live scan, ")
    }

    @Test
    fun aPassWithoutAnAnswerIsSentAgainByTheButton() {
        val page = openPass { Result.failure(LiveRetryException(retryAfterMs = 0L)) }
        awaitOnMainLooper { page.plantPage.status.action.isVisible }
        assertThat(page.finding()).isEqualTo("Checked 0 of 2")
        assertThat(page.plantPage.status.action.text.toString()).isEqualTo("Send again")
        val sent = uploads.sentBy.size

        uploads.script = { Result.success(answers) }
        page.plantPage.status.action.performClick()
        awaitOnMainLooper { page.finding() == "Pests" }
        assertThat(uploads.sentBy).hasSize(sent + 1)
        assertThat(page.plantPage.status.action.isVisible).isFalse()
    }

    @Test
    fun aRefusedGuestIsOfferedToSignInAndThePassGoesOutAgainAfterwards() {
        val quota = QuotaExhaustedException(
            plan = "guest",
            limit = 1,
            remaining = 0,
            resetAt = "2026-12-24T00:00:00Z",
            feature = MeteredFeature.LIVE_SCAN,
            guest = true,
        )
        val page = openPass {
            if (uploads.account.value == null) Result.failure(quota) else Result.success(answers)
        }
        awaitOnMainLooper { page.plantPage.status.action.isVisible }
        assertThat(ShadowDialog.getLatestDialog()?.isShowing).isTrue()
        assertThat(page.finding()).isEqualTo(activity.getString(R.string.metered_quota_title_live_scan))
        assertThat(page.plantPage.status.summary.text.toString())
            .endsWith(activity.getString(R.string.live_scan_sign_in_note))
        page.plantPage.status.action.performClick()
        assertThat(shadowOf(activity).nextStartedActivity.component?.className)
            .isEqualTo(AccountActivity::class.java.name)

        uploads.account.value = "account"
        awaitOnMainLooper { page.finding() == "Pests" }
        assertThat(uploads.sentBy).containsExactly(null, "account").inOrder()
    }

    @Test
    fun aSavedScanKnowsItsPlantAndShowsBothPhotosOfALeaf() {
        val twice = liveScanLeaf(1, resultBox, pests, true, second = liveLeafView(resultBox, pests, true))
        val leaves = listOf(twice, liveScanLeaf(2, resultBox, healthy, true))
        val photos = List(2) { index -> { byteArrayOf(index.toByte()) } }
        val seconds = listOf({ byteArrayOf(9) }, null)
        passId = UUID.randomUUID().toString()
        runBlocking {
            val plant = app.plants.savePlant(name = "Fred", species = null)
            for ((id, time) in listOf(UUID.randomUUID().toString() to 1_000L, passId to 2_000L)) {
                val scan = liveScanEntity(id, leaves, null, time, plantId = plant)
                assertThat(app.store.save(scan, null, photos, seconds)).isTrue()
            }
        }
        val page = open(passId)
        awaitOnMainLooper { page.plantPage.status.facts.isVisible }
        assertThat(page.finding()).isEqualTo("Pests")
        assertThat(page.plantPage.addToGarden.text.toString()).isEqualTo(activity.getString(R.string.added_to_garden))
        assertThat(page.plantPage.status.facts.text.toString()).startsWith("Affected leaves: 1 of 2. On ")

        page.plantPage.leaves.getChildAt(0).performClick()
        assertThat(page.leafPage.root.isVisible).isTrue()
        assertThat(page.leafPage.viewSwitch.isVisible).isTrue()
        page.nextLeaf.performClick()
        assertThat(page.toolbar.title.toString()).isEqualTo("Leaf 2 of 2")
        assertThat(page.leafPage.viewSwitch.isVisible).isFalse()
    }

    private class FakeUploads : LiveUploads {
        override val online = MutableStateFlow(true)
        override val account = MutableStateFlow<String?>(null)
        val sentBy = mutableListOf<String?>()
        var script: Script = { Result.failure(LiveRetryException()) }

        override fun isCurrent(owner: String?) = true

        override suspend fun confirm(
            frames: List<ByteArray>,
            passId: String,
            sessionId: String?,
            onUpdate: suspend (LiveUpdate) -> Unit,
        ): Result<LiveConfirmation> {
            sentBy += sessionId
            return script(onUpdate)
        }

        override suspend fun identifyWholePlant(
            jpeg: ByteArray,
            passId: String,
            locale: String,
            sessionId: String?,
        ): Result<IdentifyResponse> = Result.failure(IllegalStateException("No wide photo"))
    }
}

private typealias Script = suspend (update: suspend (LiveUpdate) -> Unit) -> Result<LiveConfirmation>
