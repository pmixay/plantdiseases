package com.plantdiseases.app.ui.live

import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.data.account.AccountApiException
import com.plantdiseases.app.data.model.StaffMe
import com.plantdiseases.app.data.model.StaffRole
import java.io.IOException
import kotlinx.coroutines.test.runTest
import org.junit.Test

/** Who may start a pass, and what the screen says when none can start. */
class LiveScanSetupTest {
    private val admin = StaffMe(true, listOf(StaffRole("admin")))
    private val refused = Result.failure<Boolean>(AccountApiException(401, "unauthorized"))
    private val unreachable = Result.failure<Boolean>(IOException())
    private val source = Source()
    private val setup = LiveScanSetup(source)

    private class Source : LiveScanSource {
        var isOpen = false
        var isSettled = true
        var role: Result<StaffMe>? = null
        var answer: Result<Boolean> = Result.success(false)
        var isOnline = true
        var isInstalled = false
        var offer: Result<Boolean> = Result.success(true)
        var news: Result<Boolean> = Result.success(true)
        val calls = mutableListOf<String>()

        override fun open() = isOpen

        override suspend fun accountSettled(): Boolean {
            calls += "account"
            return isSettled
        }

        override suspend fun staff(): Result<StaffMe>? {
            calls += "staff"
            return role
        }

        override suspend fun askOpen(): Result<Boolean> {
            calls += "open"
            return answer
        }

        override fun online() = isOnline

        override suspend fun installed() = isInstalled

        override suspend fun download(): Result<Boolean> {
            calls += "download"
            return offer
        }

        override suspend fun update(): Result<Boolean> {
            calls += "update"
            return news
        }
    }

    @Test
    fun anOpenScanStartsAtOnceForAGuest() = runTest {
        source.isOpen = true
        source.isInstalled = true
        source.isOnline = false
        assertThat(setup.access()).isNull()
        assertThat(setup.models { error("Nothing to download") }).isNull()
        assertThat(source.calls).isEmpty()
    }

    @Test
    fun aClosedScanWaitsForTheAccountBeforeItTurnsAnyoneAway() = runTest {
        source.role = Result.success(admin)
        assertThat(setup.access()).isNull()
        assertThat(source.calls).containsExactly("account", "staff").inOrder()
        assertThat(setup.staff).isEqualTo(admin)

        source.role = null
        assertThat(setup.access()).isEqualTo(LiveStep.CLOSED)
        assertThat(setup.staff).isNull()

        source.isSettled = false
        assertThat(setup.access()).isEqualTo(LiveStep.NO_SERVER)
    }

    @Test
    fun theServerCanHaveOpenedTheScanSinceTheLastAnswer() = runTest {
        source.answer = Result.success(true)
        assertThat(setup.access()).isNull()
        source.role = Result.success(StaffMe(true, listOf(StaffRole("moderator"))))
        assertThat(setup.access()).isNull()
        source.answer = Result.success(false)
        assertThat(setup.access()).isEqualTo(LiveStep.CLOSED)
    }

    @Test
    fun aFailedRoleLookupIsNotARefusal() = runTest {
        source.role = Result.failure(IOException())
        assertThat(setup.access()).isEqualTo(LiveStep.NO_SERVER)
        source.answer = unreachable
        assertThat(setup.access()).isEqualTo(LiveStep.NO_SERVER)
        source.isOnline = false
        assertThat(setup.access()).isEqualTo(LiveStep.OFFLINE)
    }

    @Test
    fun onlyAFirstScanShowsTheDownload() = runTest {
        var shown = 0
        assertThat(setup.models { shown++ }).isNull()
        assertThat(shown).isEqualTo(1)
        assertThat(source.calls).containsExactly("account", "download").inOrder()
    }

    @Test
    fun aDownloadThatFailsSaysWhy() = runTest {
        source.offer = Result.success(false)
        assertThat(setup.models {}).isEqualTo(LiveStep.NO_MODEL)
        source.offer = unreachable
        assertThat(setup.models {}).isEqualTo(LiveStep.NO_SERVER)
        source.isOnline = false
        assertThat(setup.models {}).isEqualTo(LiveStep.OFFLINE)
        source.isOnline = true
        source.offer = refused
        assertThat(setup.models {}).isEqualTo(LiveStep.CLOSED)
    }

    @Test
    fun a401ClosesTheScanOnlyWhenTheServerConfirmsIt() = runTest {
        source.offer = refused
        // An expired session on an open server.
        source.answer = Result.success(true)
        assertThat(setup.models {}).isEqualTo(LiveStep.NO_SERVER)
        // Nobody answers the second question.
        source.answer = unreachable
        assertThat(setup.models {}).isEqualTo(LiveStep.NO_SERVER)
        // A staff admin whose token was only just renewed.
        source.answer = Result.success(false)
        source.role = Result.success(admin)
        assertThat(setup.models {}).isEqualTo(LiveStep.NO_SERVER)
        source.role = Result.failure(IOException())
        assertThat(setup.models {}).isEqualTo(LiveStep.NO_SERVER)
        source.role = Result.success(StaffMe())
        assertThat(setup.models {}).isEqualTo(LiveStep.CLOSED)
    }

    @Test
    fun anUpdateBehindTheScanStopsItOnlyWhenAccessWasWithdrawn() = runTest {
        assertThat(setup.update()).isTrue()
        assertThat(source.calls).containsExactly("account", "update").inOrder()
        source.news = Result.success(false)
        assertThat(setup.update()).isTrue()
        source.news = unreachable
        assertThat(setup.update()).isTrue()
        source.news = refused
        assertThat(setup.update()).isFalse()
        source.answer = Result.success(true)
        assertThat(setup.update()).isTrue()
    }

    @Test
    fun theStaffPanelNeedsASettledAccount() = runTest {
        source.role = Result.success(admin)
        source.isSettled = false
        assertThat(setup.lookUpStaff()).isNull()
        source.isSettled = true
        assertThat(setup.lookUpStaff()).isEqualTo(admin)
        source.role = null
        assertThat(setup.lookUpStaff()).isNull()
    }
}
