package com.plantdiseases.app.push

import android.content.Context
import android.util.Log
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import com.plantdiseases.app.BuildConfig
import com.plantdiseases.app.PlantDiseasesApp
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.di.appEntryPoint
import com.plantdiseases.app.util.ForumNotificationPrefs
import kotlinx.coroutines.launch

/**
 * Firebase Cloud Messaging bootstrap + token registration.
 *
 * We deliberately don't ship google-services.json / the google-services
 * Gradle plugin, so Firebase is initialised manually from BuildConfig.FCM_*
 * (set at build time from your Firebase project). When those values are blank
 * — an unconfigured build — everything here no-ops and FCM stays dormant; the
 * WorkManager poll for community answers remains the fallback. Firebase is
 * initialised, and a token created, only for a signed-in user who has answer
 * notifications on.
 *
 * A plain Kotlin `object` — not an Android framework component — so Hilt
 * can't field-inject it via `@AndroidEntryPoint`; it resolves its repository
 * via [com.plantdiseases.app.di.AppEntryPoint] instead, same as the workers.
 */
object PushManager {
    private const val TAG = "PushManager"
    private const val KEY_TYPE = "type"
    private const val KEY_ACTOR = "actor"
    private const val TYPE_FORUM_ACTIVITY = "forum_activity"

    private fun isConfigured(): Boolean =
        BuildConfig.FCM_APP_ID.isNotBlank() &&
            BuildConfig.FCM_API_KEY.isNotBlank() &&
            BuildConfig.FCM_PROJECT_ID.isNotBlank() &&
            BuildConfig.FCM_SENDER_ID.isNotBlank()

    /** Ensure the default FirebaseApp exists. Returns false when FCM isn't
     *  configured or init failed (the caller then relies on polling). */
    fun ensureFirebase(context: Context): Boolean {
        if (!isConfigured()) return false
        val ctx = context.applicationContext
        if (FirebaseApp.getApps(ctx).isNotEmpty()) return true
        return try {
            val options = FirebaseOptions.Builder()
                .setApplicationId(BuildConfig.FCM_APP_ID)
                .setApiKey(BuildConfig.FCM_API_KEY)
                .setProjectId(BuildConfig.FCM_PROJECT_ID)
                .setGcmSenderId(BuildConfig.FCM_SENDER_ID)
                .build()
            FirebaseApp.initializeApp(ctx, options)
            true
        } catch (_: Exception) {
            Log.w(TAG, "Firebase init failed")
            false
        }
    }

    /** Fetch the current FCM token and register it with the server, scoped to
     *  the community-answer notification switch (Profile).
     *  Safe to call on every app start / opt-in — the server upserts by token. */
    fun registerIfEnabled(context: Context) {
        val ctx = context.applicationContext
        if (!ForumNotificationPrefs.answersEnabled(ctx)) return
        val authRepository = appEntryPoint(ctx).authRepository()
        val expectedSessionId = (authRepository.state.value as? AuthState.Authenticated)
            ?.session
            ?.sessionId
            ?: return
        if (!ensureFirebase(ctx)) return
        // The Application is still needed for appScope (an app-lifecycle scope).
        val app = ctx as PlantDiseasesApp
        // Deprecated in favour of Firebase Installation IDs — see the note on
        // PlantMessagingService.onNewToken for why this stays on tokens.
        @Suppress("DEPRECATION")
        FirebaseMessaging.getInstance().token
            .addOnSuccessListener { token ->
                if (token.isNullOrBlank()) return@addOnSuccessListener
                if (!registrationStillAllowed(ctx, authRepository.state.value, expectedSessionId)) {
                    return@addOnSuccessListener
                }
                app.appScope.launch {
                    if (!registrationStillAllowed(ctx, authRepository.state.value, expectedSessionId)) {
                        return@launch
                    }
                    val registered = authRepository.registerPush(token, expectedSessionId) {
                        registrationStillAllowed(ctx, authRepository.state.value, expectedSessionId)
                    }
                    if (registered.isSuccess) ForumNotificationPrefs.setPushRegistered(ctx, true)
                }
            }
            .addOnFailureListener { Log.w(TAG, "FCM token fetch failed") }
    }

    /**
     * Bring the server's record of this device in line with the Profile
     * switch: register the token when answers are on, and ask the server to
     * stop sending to this device when they are off. Called on start and on
     * every switch change, so an opt-out that could not reach the server
     * (offline) is repeated until it does.
     */
    fun syncRegistration(context: Context) {
        val ctx = context.applicationContext
        if (ForumNotificationPrefs.answersEnabled(ctx)) {
            registerIfEnabled(ctx)
            return
        }
        if (!ForumNotificationPrefs.pushRegistered(ctx)) return
        val authRepository = appEntryPoint(ctx).authRepository()
        if (authRepository.state.value !is AuthState.Authenticated) return
        (ctx as PlantDiseasesApp).appScope.launch {
            if (authRepository.disablePush().isSuccess) {
                ForumNotificationPrefs.setPushRegistered(ctx, false)
            }
        }
    }

    /**
     * The community actor a server wake-up is addressed to, or null when
     * [data] is not one. The server sends `type` and `actor` and nothing else.
     */
    internal fun forumActivityTarget(data: Map<String, String>): String? {
        if (data[KEY_TYPE] != TYPE_FORUM_ACTIVITY) return null
        return data[KEY_ACTOR]?.takeIf { it.isNotBlank() }
    }

    internal fun registrationStillAllowed(
        context: Context,
        state: AuthState,
        expectedSessionId: String,
    ): Boolean = registrationStillAllowed(
        notificationsEnabled = ForumNotificationPrefs.answersEnabled(context),
        state = state,
        expectedSessionId = expectedSessionId,
    )

    internal fun registrationStillAllowed(
        notificationsEnabled: Boolean,
        state: AuthState,
        expectedSessionId: String,
    ): Boolean = notificationsEnabled &&
        (state as? AuthState.Authenticated)?.session?.sessionId == expectedSessionId

    internal fun notificationBelongsToAuthenticatedActor(
        targetCommunityActorId: String?,
        state: AuthState,
    ): Boolean {
        val currentActorId = (state as? AuthState.Authenticated)
            ?.profile
            ?.communityActorId
            ?: return false
        return !targetCommunityActorId.isNullOrBlank() && targetCommunityActorId == currentActorId
    }
}
