package com.plantdiseases.app.util

import android.app.Application
import android.app.NotificationManager
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** The Profile switch for answer notifications shows on only when Android may post them. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class ForumNotificationPrefsTest {

    private val context: Context
        get() = ApplicationProvider.getApplicationContext()

    private fun notificationsAllowed(allowed: Boolean) {
        val manager = context.getSystemService(NotificationManager::class.java)
        shadowOf(manager).setNotificationsEnabled(allowed)
    }

    @Test
    fun aRefusedPermissionShowsTheSwitchOffButKeepsTheWish() {
        notificationsAllowed(false)

        assertThat(ForumNotificationPrefs.answersEnabled(context)).isTrue()
        assertThat(ForumNotificationPrefs.answersDelivered(context)).isFalse()
    }

    @Test
    fun theSwitchFollowsTheWishOnceNotificationsAreAllowed() {
        notificationsAllowed(true)
        assertThat(ForumNotificationPrefs.answersDelivered(context)).isTrue()

        ForumNotificationPrefs.setAnswersEnabled(context, false)
        assertThat(ForumNotificationPrefs.answersDelivered(context)).isFalse()
    }

    @Test
    fun thePermissionRequestIsRememberedOnce() {
        assertThat(ForumNotificationPrefs.permissionAsked(context)).isFalse()
        ForumNotificationPrefs.markPermissionAsked(context)
        assertThat(ForumNotificationPrefs.permissionAsked(context)).isTrue()
    }

    @Test
    fun theServerRegistrationIsRememberedUntilAnOptOutIsConfirmed() {
        assertThat(ForumNotificationPrefs.pushRegistered(context)).isFalse()

        ForumNotificationPrefs.setPushRegistered(context, true)
        assertThat(ForumNotificationPrefs.pushRegistered(context)).isTrue()

        ForumNotificationPrefs.setPushRegistered(context, false)
        assertThat(ForumNotificationPrefs.pushRegistered(context)).isFalse()
    }
}
