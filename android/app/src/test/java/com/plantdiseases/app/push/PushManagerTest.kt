package com.plantdiseases.app.push

import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.testutil.FakeAccountApi
import org.junit.Test

class PushManagerTest {
    private val session = FakeAccountApi.session()
    private val authenticated = AuthState.Authenticated(FakeAccountApi.profile(), session)

    @Test
    fun registrationStillAllowed_requiresOptInAndSameAuthenticatedSession() {
        assertThat(
            PushManager.registrationStillAllowed(
                notificationsEnabled = true,
                state = authenticated,
                expectedSessionId = session.sessionId,
            ),
        ).isTrue()

        assertThat(
            PushManager.registrationStillAllowed(
                notificationsEnabled = false,
                state = authenticated,
                expectedSessionId = session.sessionId,
            ),
        ).isFalse()
        assertThat(
            PushManager.registrationStillAllowed(
                notificationsEnabled = true,
                state = AuthState.Guest,
                expectedSessionId = session.sessionId,
            ),
        ).isFalse()
        assertThat(
            PushManager.registrationStillAllowed(
                notificationsEnabled = true,
                state = AuthState.Restoring,
                expectedSessionId = session.sessionId,
            ),
        ).isFalse()
        assertThat(
            PushManager.registrationStillAllowed(
                notificationsEnabled = true,
                state = AuthState.Unavailable(authenticated),
                expectedSessionId = session.sessionId,
            ),
        ).isFalse()
        assertThat(
            PushManager.registrationStillAllowed(
                notificationsEnabled = true,
                state = authenticated,
                expectedSessionId = "another-session",
            ),
        ).isFalse()
    }

    @Test
    fun notificationRequiresExactAuthenticatedActorBinding() {
        assertThat(
            PushManager.notificationBelongsToAuthenticatedActor(
                targetCommunityActorId = FakeAccountApi.ACTOR_ID,
                state = authenticated,
            ),
        ).isTrue()
        assertThat(
            PushManager.notificationBelongsToAuthenticatedActor(
                targetCommunityActorId = "another-actor",
                state = authenticated,
            ),
        ).isFalse()
        assertThat(
            PushManager.notificationBelongsToAuthenticatedActor(
                targetCommunityActorId = null,
                state = authenticated,
            ),
        ).isFalse()
        assertThat(
            PushManager.notificationBelongsToAuthenticatedActor(
                targetCommunityActorId = FakeAccountApi.ACTOR_ID,
                state = AuthState.Guest,
            ),
        ).isFalse()
    }

    @Test
    fun onlyAForumActivityMessageWithAnActorIsAWakeUp() {
        val actor = FakeAccountApi.ACTOR_ID

        assertThat(PushManager.forumActivityTarget(mapOf("type" to "forum_activity", "actor" to actor)))
            .isEqualTo(actor)
        assertThat(PushManager.forumActivityTarget(mapOf("type" to "forum_activity"))).isNull()
        assertThat(PushManager.forumActivityTarget(mapOf("type" to "forum_activity", "actor" to " "))).isNull()
        assertThat(PushManager.forumActivityTarget(mapOf("type" to "promo", "actor" to actor))).isNull()
        assertThat(PushManager.forumActivityTarget(mapOf("actor" to actor))).isNull()
        assertThat(PushManager.forumActivityTarget(emptyMap())).isNull()
    }
}
