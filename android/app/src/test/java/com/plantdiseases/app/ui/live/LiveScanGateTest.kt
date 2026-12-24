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
    fun anOpenServerShowsTheEntryToEveryoneWithoutARoleLookup() = runTest {
        ModelFamilyPrefs.setLiveScanOpen(context, true)
        for (session in listOf(null, "signed-in")) {
            button.visibility = View.GONE
            gate.refresh(button, session) { error("An open live scan needs no role") }
            assertThat(button.visibility).isEqualTo(View.VISIBLE)
        }
        ModelFamilyPrefs.setLiveScanOpen(context, false)
        gate.refresh(button, null) { error("A guest has no role") }
        assertThat(button.visibility).isEqualTo(View.GONE)
    }

    @Test
    fun staffToolsNeedAnAdminAlsoWhenTheScanIsOpen() {
        val moderator = StaffMe(true, listOf(StaffRole("moderator")))
        for (open in listOf(true, false)) {
            assertThat(LiveAccess(open).staffTools).isFalse()
            assertThat(LiveAccess(open, moderator).staffTools).isFalse()
            assertThat(LiveAccess(open, admin.copy(available = false)).staffTools).isFalse()
            assertThat(LiveAccess(open, admin).staffTools).isTrue()
            assertThat(LiveAccess(open, admin).canScan).isTrue()
            assertThat(LiveAccess(open, moderator).canScan).isEqualTo(open)
            assertThat(LiveAccess(open).canScan).isEqualTo(open)
        }
    }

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
