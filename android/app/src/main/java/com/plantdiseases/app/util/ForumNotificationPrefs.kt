package com.plantdiseases.app.util

import android.content.Context
import androidx.core.app.NotificationManagerCompat

/**
 * Notifications for answers on the user's community posts: the Profile switch
 * that turns them off, and the alert times behind the hourly limit
 * ([com.plantdiseases.app.push.ForumAnswerNotifier]). On by default; the
 * in-app notification centre keeps every answer either way.
 */
object ForumNotificationPrefs {
    private const val PREFS = "forum_answer_notifications"
    private const val KEY_ENABLED = "answers_enabled"
    private const val KEY_ALERTS = "recent_alerts"
    private const val KEY_PERMISSION_ASKED = "permission_asked"
    private const val KEY_PUSH_REGISTERED = "push_registered"
    private const val HOUR_S = 60 * 60L

    fun answersEnabled(context: Context): Boolean = prefs(context).getBoolean(KEY_ENABLED, true)

    fun setAnswersEnabled(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY_ENABLED, enabled).apply()
    }

    /**
     * What the Profile switch shows: answers are wanted AND Android may post them.
     * Without the notification permission (refused, or turned off in system
     * settings) every alert would be dropped, so the switch must not read as on.
     */
    fun answersDelivered(context: Context): Boolean =
        answersEnabled(context) && NotificationManagerCompat.from(context).areNotificationsEnabled()

    /** Whether the switch has asked for the notification permission before. */
    fun permissionAsked(context: Context): Boolean = prefs(context).getBoolean(KEY_PERMISSION_ASKED, false)

    fun markPermissionAsked(context: Context) {
        prefs(context).edit().putBoolean(KEY_PERMISSION_ASKED, true).apply()
    }

    /**
     * Whether the server may still hold this device's push token. Set after a
     * registration, cleared once the server confirmed an opt-out, so an
     * opt-out made offline is repeated ([com.plantdiseases.app.push.PushManager.syncRegistration]).
     */
    fun pushRegistered(context: Context): Boolean = prefs(context).getBoolean(KEY_PUSH_REGISTERED, false)

    fun setPushRegistered(context: Context, registered: Boolean) {
        prefs(context).edit().putBoolean(KEY_PUSH_REGISTERED, registered).apply()
    }

    /** Alert times (seconds) within the last hour. */
    fun recentAlerts(context: Context): List<Long> =
        prefs(context).getString(KEY_ALERTS, "").orEmpty()
            .split(',')
            .mapNotNull { it.trim().toLongOrNull() }

    fun recordAlerts(context: Context, nowS: Long, count: Int) {
        val kept = recentAlerts(context).filter { nowS - it < HOUR_S } + List(count) { nowS }
        prefs(context).edit().putString(KEY_ALERTS, kept.joinToString(",")).apply()
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
