package com.plantdiseases.app.worker

import android.content.Context
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.plantdiseases.app.di.appEntryPoint
import com.plantdiseases.app.util.live.passesByItself
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.concurrent.TimeUnit

/**
 * Sends the session report of an admin's finished live scan to the server. It holds measurements and
 * no photo. The report lies beside the saved scan, so a deleted scan sends nothing. A server that does
 * not take reports yet, or an account that lost the role, ends the work without a word.
 */
class LiveReportWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        val passId = inputData.getString(PASS_ID) ?: return Result.failure()
        val app = appEntryPoint(applicationContext)
        val report = withContext(Dispatchers.IO) {
            runCatching { app.liveScanStore().reportFile(passId).takeIf { it.isFile }?.readText() }.getOrNull()
        } ?: return Result.failure()
        val sent = app.liveScanRepository().sendReport(passId, report)
        val error = sent.exceptionOrNull()
        return when {
            error == null -> Result.success()
            error.passesByItself && runAttemptCount < MAX_ATTEMPTS -> Result.retry()
            else -> Result.failure()
        }
    }

    companion object {
        private const val TAG = "LiveReportWorker"
        private const val PASS_ID = "pass_id"
        private const val MAX_ATTEMPTS = 8
        private const val FIRST_RETRY_SECONDS = 60L

        internal fun workName(passId: String) = "live_report_$passId"

        /** One delivery per scan, also when the page asks again after a rotation. */
        fun enqueue(context: Context, passId: String) {
            val request = OneTimeWorkRequestBuilder<LiveReportWorker>()
                .setInputData(workDataOf(PASS_ID to passId))
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, FIRST_RETRY_SECONDS, TimeUnit.SECONDS)
                .build()
            try {
                WorkManager.getInstance(context.applicationContext)
                    .enqueueUniqueWork(workName(passId), ExistingWorkPolicy.KEEP, request)
            } catch (error: IllegalStateException) {
                // Robolectric runs without WorkManager. A report is never worth a failed scan.
                Log.w(TAG, "The report was not queued", error)
            }
        }
    }
}
