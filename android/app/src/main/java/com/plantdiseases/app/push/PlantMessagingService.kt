package com.plantdiseases.app.push

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import com.plantdiseases.app.PlantDiseasesApp
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.util.ForumNotificationPrefs
import com.plantdiseases.app.worker.ForumAnswerCheckWorker
import dagger.hilt.android.AndroidEntryPoint
import kotlinx.coroutines.launch
import javax.inject.Inject

/**
 * The FCM receiver. The server sends one kind of message, a DATA message that
 * says "this community account has new activity" and nothing else: no post,
 * answer, nickname or text passes through Google. The phone answers by running
 * [ForumAnswerCheckWorker], which fetches the activity from our own server and
 * shows it through [ForumAnswerNotifier], the same path as the half-hourly
 * check. That check stays as the fallback for phones without Google services
 * and for builds with FCM configuration empty.
 */
@AndroidEntryPoint
class PlantMessagingService : FirebaseMessagingService() {

    @Inject
    lateinit var authRepository: AuthRepository

    override fun onCreate() {
        super.onCreate()
        // Firebase is initialised by hand (PushManager), normally on the way to
        // registering the token. A message can start the process before that.
        PushManager.ensureFirebase(applicationContext)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val ctx = applicationContext
        val actorId = PushManager.forumActivityTarget(message.data) ?: return
        if (!ForumNotificationPrefs.answersEnabled(ctx)) return
        // The time allowed here is short and the process may still be restoring
        // its sign-in, so the worker does the rest, including the check that
        // the message is for the account signed in now.
        ForumAnswerCheckWorker.enqueueWake(ctx, actorId)
    }

    // Firebase deprecated onNewToken/getToken in firebase-messaging 25.1.0 in
    // favour of Firebase Installation IDs. Tokens still work and Google has
    // published no FID migration guide; moving would also mean changing the
    // account service (its push_devices rows hold the token) and the wire
    // format between them, so it is a coordinated change, not a lint fix.
    @Suppress("OVERRIDE_DEPRECATION")
    override fun onNewToken(token: String) {
        val ctx = applicationContext
        if (!ForumNotificationPrefs.answersEnabled(ctx)) return
        val expectedSessionId = (authRepository.state.value as? AuthState.Authenticated)
            ?.session
            ?.sessionId
            ?: return
        // The Application is still needed for appScope (an app-lifecycle scope).
        val app = ctx as PlantDiseasesApp
        app.appScope.launch {
            if (!PushManager.registrationStillAllowed(ctx, authRepository.state.value, expectedSessionId)) {
                return@launch
            }
            val registered = authRepository.registerPush(token, expectedSessionId) {
                PushManager.registrationStillAllowed(ctx, authRepository.state.value, expectedSessionId)
            }
            if (registered.isSuccess) ForumNotificationPrefs.setPushRegistered(ctx, true)
        }
    }
}
