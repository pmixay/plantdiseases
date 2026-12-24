package com.plantdiseases.app.ui.live

import android.app.Application
import android.view.View
import android.widget.ImageButton
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.data.model.StaffMe
import com.plantdiseases.app.data.model.StaffRole
import com.plantdiseases.app.util.ModelFamilyPrefs
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveScanGateTest {
    private val context = ApplicationProvider.getApplicationContext<Application>()
    private val button = ImageButton(context)
    private var now = 0L
    private val gate = LiveScanGate { now }
    private val admin = StaffMe(true, listOf(StaffRole("admin")))

    @Test
    fun guestAndOfflineNeverQueryStaffOrUseACachedAnswer() = runTest {
        gate.refresh(button, "signed-in") { Result.success(admin) }
        assertThat(button.visibility).isEqualTo(View.VISIBLE)

        gate.refresh(button, null) { error("Neither a guest nor an offline account can look up a role") }
        assertThat(button.visibility).isEqualTo(View.GONE)
        gate.refresh(button, "signed-in") { Result.failure(IllegalStateException()) }
        assertThat(button.visibility).isEqualTo(View.GONE)
    }

    @Test
    fun failureUnavailableAndOtherStaffStayHidden() = runTest {
        val responses = listOf(
            Result.failure(IllegalStateException()),
            Result.success(admin.copy(available = false)),
            Result.success(StaffMe(available = true)),
            Result.success(StaffMe(true, listOf(StaffRole("moderator"), StaffRole("expert")))),
        )
        for (result in responses) {
            button.visibility = View.VISIBLE
            gate.refresh(button, "signed-in") { result }
            assertThat(button.visibility).isEqualTo(View.GONE)
        }
    }

    @Test
    fun onlyPositiveAnswersAreCachedForFiveMinutesPerSession() = runTest {
        gate.refresh(button, "first") { Result.success(admin) }
        now = 299_999
        gate.refresh(button, "first") { error("The positive entry should still be valid") }
        assertThat(button.visibility).isEqualTo(View.VISIBLE)

        now++
        gate.refresh(button, "first") { Result.success(StaffMe()) }
        assertThat(button.visibility).isEqualTo(View.GONE)
        gate.refresh(button, "first") { Result.success(admin) }
        assertThat(button.visibility).isEqualTo(View.VISIBLE)
        gate.refresh(button, "second") { Result.success(StaffMe()) }
        assertThat(button.visibility).isEqualTo(View.GONE)
    }

    @Test
    fun theButtonStaysWhileAnAdmittedAccountIsAskedAgain() = runTest {
        gate.refresh(button, "first") { Result.success(admin) }
        now = 300_000
        gate.refresh(button, "first") {
            assertThat(button.visibility).isEqualTo(View.VISIBLE)
            Result.failure(IllegalStateException())
        }
        assertThat(button.visibility).isEqualTo(View.GONE)
        gate.refresh(button, "second") {
            assertThat(button.visibility).isEqualTo(View.GONE)
            Result.success(admin)
        }
        assertThat(button.visibility).isEqualTo(View.VISIBLE)
    }

    @Test
    fun anOpenServerShowsTheButtonToEverybodyUntilItSaysOtherwise() = runTest {
        ModelFamilyPrefs.setLiveScanOpen(context, true)
        for (session in listOf(null, "signed-in")) {
            button.visibility = View.GONE
            gate.refresh(button, session) { error("Nobody needs a role on an open server") }
            assertThat(button.visibility).isEqualTo(View.VISIBLE)
        }
        ModelFamilyPrefs.setLiveScanOpen(context, false)
        gate.refresh(button, null) { error("A guest has no role") }
        assertThat(button.visibility).isEqualTo(View.GONE)
        gate.refresh(button, "signed-in") { Result.success(StaffMe()) }
        assertThat(button.visibility).isEqualTo(View.GONE)
    }

    @Test
    fun staffAdminsCanScanOnAnyServerAndOthersOnAnOpenOne() {
        val moderator = StaffMe(true, listOf(StaffRole("moderator")))
        for (person in listOf(null, StaffMe(), moderator, admin.copy(available = false))) {
            assertThat(LiveAccess(open = false, person).canScan).isFalse()
            assertThat(LiveAccess(open = true, person).canScan).isTrue()
            // Its metrics are for the staff, whoever can scan.
            assertThat(person.seesLiveReport()).isFalse()
        }
        assertThat(LiveAccess(open = false, admin).canScan).isTrue()
    }

    @Test
    fun theLastWordOfTheServerIsRemembered() {
        assertThat(LiveAccess.remembered(context).canScan).isFalse()
        assertThat(LiveAccess.remembered(context, admin).canScan).isTrue()
        ModelFamilyPrefs.setLiveScanOpen(context, true)
        assertThat(LiveAccess.remembered(context).canScan).isTrue()
    }

    @Test
    fun onlyAFreshAdminAnswerAllowsTheReport() {
        assertThat(admin.seesLiveReport()).isTrue()
        assertThat(admin.copy(available = false).seesLiveReport()).isFalse()
        assertThat(StaffMe(true, listOf(StaffRole("moderator"))).seesLiveReport()).isFalse()
        assertThat((null as StaffMe?).seesLiveReport()).isFalse()
    }

    @Test
    fun aCancelledLookupCannotRevealTheButtonOrWarmTheCache() = runTest {
        val started = CompletableDeferred<Unit>()
        val pending = launch {
            gate.refresh(button, "first") {
                started.complete(Unit)
                runCatching { CompletableDeferred<StaffMe>().await() }.recover { admin }
            }
        }
        started.await()
        pending.cancelAndJoin()
        assertThat(button.visibility).isEqualTo(View.GONE)
        gate.refresh(button, "first") { Result.success(StaffMe()) }
        assertThat(button.visibility).isEqualTo(View.GONE)
    }
}
