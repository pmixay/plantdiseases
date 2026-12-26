package com.plantdiseases.app.worker

import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.testutil.FakeAccountApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import org.junit.Test

/** When the community check may run, for the half-hourly poll and for a server push. */
class ForumAnswerCheckWorkerTest {
    private val authenticated = AuthState.Authenticated(FakeAccountApi.profile(), FakeAccountApi.session())

    @Test
    fun thePeriodicCheckRunsInAnySettledState() {
        assertThat(ForumAnswerCheckWorker.mayCheck(pushedFor = null, state = authenticated)).isTrue()
        assertThat(ForumAnswerCheckWorker.mayCheck(pushedFor = null, state = AuthState.Guest)).isTrue()
    }

    @Test
    fun aPushedCheckRunsOnlyForTheAccountSignedInNow() {
        val mine = FakeAccountApi.ACTOR_ID

        assertThat(ForumAnswerCheckWorker.mayCheck(mine, authenticated)).isTrue()
        assertThat(ForumAnswerCheckWorker.mayCheck("00000000-0000-4000-8000-00000000ffff", authenticated)).isFalse()
        assertThat(ForumAnswerCheckWorker.mayCheck(mine, AuthState.Guest)).isFalse()
        assertThat(ForumAnswerCheckWorker.mayCheck(mine, AuthState.Unavailable(authenticated))).isFalse()
        assertThat(ForumAnswerCheckWorker.mayCheck("", authenticated)).isFalse()
    }

    @Test
    fun aSettledSignInStateIsReturnedAtOnce() = runTest {
        val state = MutableStateFlow<AuthState>(authenticated)

        assertThat(ForumAnswerCheckWorker.settledAuthState(state)).isEqualTo(authenticated)
    }

    @Test
    fun theCheckWaitsForTheStartUpRestoreToFinish() = runTest {
        val state = MutableStateFlow<AuthState>(AuthState.Restoring)
        launch {
            delay(5_000)
            state.value = authenticated
        }

        assertThat(ForumAnswerCheckWorker.settledAuthState(state, timeoutMs = 30_000)).isEqualTo(authenticated)
    }

    @Test
    fun aRestoreThatNeverFinishesGivesUpAfterTheTimeout() = runTest {
        val state = MutableStateFlow<AuthState>(AuthState.Restoring)

        assertThat(ForumAnswerCheckWorker.settledAuthState(state, timeoutMs = 30_000)).isNull()
    }
}
