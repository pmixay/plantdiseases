package com.plantdiseases.app.worker

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.di.appEntryPoint
import com.plantdiseases.app.push.ForumAnswerNotifier
import com.plantdiseases.app.push.PushManager
import com.plantdiseases.app.util.ForumNotificationPrefs
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Checks Community activity (answers on the user's posts, replies to their
 * answers, accepted answers) and notifies about new ones. It runs two ways:
 * every half hour ([PERIODIC]), which is what reaches a phone without Google
 * services, and at once when the server's push says there is something new
 * ([enqueueWake]). The push carries no content, so both ways import through
 * the same [com.plantdiseases.app.data.repository.ForumNotificationSync] the
 * notification centre uses, and an answer already seen in the app never pops
 * up later. Off when the user turns answer notifications off in Profile.
 *
 * Resolves its dependencies via [appEntryPoint]; see
 * [com.plantdiseases.app.di.AppEntryPoint] for why there is no HiltWorkerFactory.
 */
class ForumAnswerCheckWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val ctx = applicationContext
        if (!ForumNotificationPrefs.answersEnabled(ctx)) {
            return Result.success()
        }
        val entryPoint = appEntryPoint(ctx)
        // A process started for this work is still restoring its sign-in, and
        // the sync reads as signed out until that finishes.
        val state = settledAuthState(entryPoint.authRepository().state)
            ?: return if (runAttemptCount < MAX_RESTORE_RETRIES) Result.retry() else Result.success()
        if (!mayCheck(inputData.getString(KEY_ACTOR), state)) return Result.success()
        val imported = entryPoint.forumNotificationSync().sync()
        ForumAnswerNotifier.notify(ctx, imported)
        return Result.success()
    }

    companion object {
        const val PERIODIC = "forum_answer_check"
        const val PUSHED = "forum_answer_check_pushed"
        internal const val KEY_ACTOR = "actor"
        private const val RESTORE_WAIT_MS = 30_000L
        private const val MAX_RESTORE_RETRIES = 2

        /**
         * Run the check now because a push said [actorId] has new activity.
         * A wake-up that arrives during a running check is queued behind it,
         * since that check may have read the server before the new answer.
         */
        fun enqueueWake(context: Context, actorId: String) {
            val request = OneTimeWorkRequestBuilder<ForumAnswerCheckWorker>()
                .setConstraints(
                    Constraints.Builder()
                        .setRequiredNetworkType(NetworkType.CONNECTED)
                        .build(),
                )
                .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
                .setInputData(workDataOf(KEY_ACTOR to actorId))
                .build()
            WorkManager.getInstance(context)
                .enqueueUniqueWork(PUSHED, ExistingWorkPolicy.APPEND_OR_REPLACE, request)
        }

        /** The sign-in state once the start-up restore finished, or null when
         *  it is still running after [timeoutMs]. */
        internal suspend fun settledAuthState(
            state: StateFlow<AuthState>,
            timeoutMs: Long = RESTORE_WAIT_MS,
        ): AuthState? = withTimeoutOrNull(timeoutMs) { state.first { it !is AuthState.Restoring } }

        /**
         * The periodic check ([pushedFor] is null) always runs; the sync does
         * nothing when signed out. A pushed check runs only for the account the
         * push was addressed to: the phone may have changed accounts since the
         * server stored its token.
         */
        internal fun mayCheck(pushedFor: String?, state: AuthState): Boolean =
            pushedFor == null || PushManager.notificationBelongsToAuthenticatedActor(pushedFor, state)
    }
}
