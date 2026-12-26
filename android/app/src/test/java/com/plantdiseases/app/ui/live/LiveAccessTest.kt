package com.plantdiseases.app.ui.live

import com.google.common.truth.Truth.assertThat
import com.google.common.truth.Truth.assertWithMessage
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.account.AuthProvider
import com.plantdiseases.app.data.model.StaffMe
import com.plantdiseases.app.data.model.StaffRole
import com.plantdiseases.app.testutil.FakeAccountApi
import org.junit.Test

class LiveAccessTest {
    private val member = AuthState.Authenticated(FakeAccountApi.profile(), FakeAccountApi.session())
    private val session = FakeAccountApi.session().sessionId
    private val signingUp = AuthState.ProfileRequired(AuthProvider.YANDEX, "synthetic-signup-token", 300)
    private val nobody = Result.success(StaffMe(available = true))
    private val admin = Result.success(StaffMe(true, listOf(StaffRole("admin"))))
    private val noAnswer = Result.failure<StaffMe>(IllegalStateException())

    /** The answer for somebody who opened the screen in this very state. */
    private fun decide(state: AuthState, open: Boolean?, role: Result<StaffMe>? = null) =
        LiveAccess.decide(LiveOwner.of(state), state, open, role)

    @Test
    fun aPassBelongsToTheAccountThatCannotBeReadAndNeverToAGuestInItsPlace() {
        assertThat(LiveOwner.of(member)).isEqualTo(LiveOwner(session))
        assertThat(LiveOwner.of(AuthState.Unavailable(member))).isEqualTo(LiveOwner(session))
        assertThat(LiveOwner.of(AuthState.Unavailable())).isNull()
        assertThat(LiveOwner.of(AuthState.Restoring)).isNull()
        assertThat(LiveOwner.of(AuthState.Guest)).isEqualTo(LiveOwner(null))
        assertThat(LiveOwner.of(signingUp)).isEqualTo(LiveOwner(null))
    }

    @Test
    fun anOpenServerLetsEverybodyInWhoseAccountIsKnown() {
        for (state in listOf(AuthState.Guest, signingUp, AuthState.Unavailable(member))) {
            assertWithMessage("$state").that(decide(state, open = true)?.canScan).isTrue()
        }
        for (role in listOf(nobody, admin, noAnswer)) {
            assertThat(decide(member, open = true, role)?.canScan).isTrue()
        }
        // The pass would go out as a guest's, and the account may be back in a second.
        assertThat(decide(AuthState.Unavailable(), open = true)).isNull()
        assertThat(decide(AuthState.Restoring, open = true)).isNull()
    }

    @Test
    fun aClosedServerRefusesOnlyThoseItIsSureAbout() {
        assertThat(decide(AuthState.Guest, open = false)?.canScan).isFalse()
        assertThat(decide(member, open = false, nobody)?.canScan).isFalse()
        assertThat(decide(member, open = false, admin)?.canScan).isTrue()
        // Any of these may be an admin.
        assertThat(decide(member, open = false, noAnswer)).isNull()
        assertThat(decide(AuthState.Unavailable(member), open = false)).isNull()
        assertThat(decide(AuthState.Unavailable(), open = false)).isNull()
        assertThat(decide(AuthState.Restoring, open = false)).isNull()
    }

    @Test
    fun aServerThatDoesNotAnswerRefusesNobody() {
        val states = listOf(AuthState.Guest, AuthState.Unavailable(member), AuthState.Unavailable(), AuthState.Restoring)
        for (state in states) {
            assertWithMessage("$state").that(decide(state, open = null)).isNull()
        }
        assertThat(decide(member, open = null, nobody)).isNull()
        assertThat(decide(member, open = null, noAnswer)).isNull()
        assertThat(decide(member, open = null, admin)?.canScan).isTrue()
    }

    @Test
    fun theAnswerKeepsTheRoleForTheReport() {
        assertThat(decide(member, open = true, admin)?.staff.seesLiveReport()).isTrue()
        assertThat(decide(member, open = true, noAnswer)?.staff.seesLiveReport()).isFalse()
    }
}
