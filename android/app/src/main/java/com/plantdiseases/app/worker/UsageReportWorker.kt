package com.plantdiseases.app.worker

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.plantdiseases.app.di.appEntryPoint
import com.plantdiseases.app.util.usage.UsageReportScheduler
import com.plantdiseases.app.util.usage.UsageSendOutcome
import kotlinx.coroutines.CancellationException
import java.util.concurrent.TimeUnit

/**
 * Delivers the anonymous daily usage report (docs/USAGE_METRICS.md section 2).
 * Gets its dependency through [appEntryPoint] like the other workers (no
 * HiltWorkerFactory). The report is marked sent only by
 * [com.plantdiseases.app.util.usage.UsageReporter] after the server accepted
 * it; a failed attempt changes nothing and WorkManager retries with backoff.
 */
class UsageReportWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result = try {
        when (appEntryPoint(applicationContext).usageReporter().sendDailyReport()) {
            UsageSendOutcome.SENT, UsageSendOutcome.ALREADY_SENT -> Result.success()
            UsageSendOutcome.RETRY -> if (runAttemptCount < MAX_ATTEMPTS) Result.retry() else Result.failure()
            UsageSendOutcome.REJECTED -> Result.failure()
        }
    } catch (failure: CancellationException) {
        throw failure
    } catch (_: Exception) {
        if (runAttemptCount < MAX_ATTEMPTS) Result.retry() else Result.failure()
    }

    private companion object {
        const val MAX_ATTEMPTS = 8
    }
}

/**
 * Queues [UsageReportWorker] as unique one-time work: KEEP, so the several
 * app starts of one day queue a single delivery, behind a network constraint
 * with exponential backoff.
 */
class WorkManagerUsageReportScheduler(context: Context) : UsageReportScheduler {
    private val applicationContext = context.applicationContext

    override fun schedule() {
        val request = OneTimeWorkRequestBuilder<UsageReportWorker>()
            .setConstraints(
                Constraints.Builder()
                    .setRequiredNetworkType(NetworkType.CONNECTED)
                    .build(),
            )
            .setBackoffCriteria(
                BackoffPolicy.EXPONENTIAL,
                INITIAL_BACKOFF_SECONDS,
                TimeUnit.SECONDS,
            )
            .build()
        try {
            WorkManager.getInstance(applicationContext).enqueueUniqueWork(
                UNIQUE_WORK_NAME,
                ExistingWorkPolicy.KEEP,
                request,
            )
        } catch (_: IllegalStateException) {
            // WorkManager is not initialised (Robolectric never runs the
            // androidx.startup provider). Usage counting is best-effort and
            // must never break an app start; the next start queues again.
        }
    }

    companion object {
        const val UNIQUE_WORK_NAME = "usage_daily_report"
        private const val INITIAL_BACKOFF_SECONDS = 60L
    }
}
