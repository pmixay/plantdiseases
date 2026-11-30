package com.plantdiseases.app.util.usage

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import com.plantdiseases.app.BuildConfig
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.isEffectivelyAbstained
import com.plantdiseases.app.data.remote.UsageDailyApi
import com.plantdiseases.app.data.remote.UsageDailyResult
import com.plantdiseases.app.util.LocaleHelper
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull

/** Reads the report dimensions that are not stored: version, API level,
 *  sign-in state (as a boolean only), UI language and install times. */
fun interface UsageEnvironment {
    suspend fun inputs(): UsageReportInputs
}

/** Queues the daily report delivery (WorkManager in the app). */
fun interface UsageReportScheduler {
    fun schedule()
}

/** What one delivery attempt of the daily report came to. */
enum class UsageSendOutcome {
    /** The server accepted today's report and it is marked sent. */
    SENT,

    /** Today's report had already been sent; nothing was posted. */
    ALREADY_SENT,

    /** Not delivered, try again later. Nothing was marked. */
    RETRY,

    /** Not delivered and not worth retrying. Nothing was marked. */
    REJECTED,
}

/**
 * The anonymous daily usage report (docs/USAGE_METRICS.md section 2): counts
 * app starts and on-device scans locally, queues one report per UTC day and
 * marks it sent only once the server accepted it. The report carries counts
 * and coarse dimensions only, never an account, installation or device
 * identifier, and is posted without the account bearer.
 */
class UsageReporter(
    private val store: UsageStatsStore,
    private val api: UsageDailyApi,
    private val environment: UsageEnvironment,
    private val scheduler: UsageReportScheduler,
) {

    /** An app start (process start, or back in the foreground after 30
     *  minutes): count it and queue today's report if it is still due. */
    fun onAppStart() {
        if (store.recordAppStart()) scheduler.schedule()
    }

    /** One on-device (Aqua) result. Server scans are counted by the server. */
    fun recordAquaScan(response: AnalysisResponse) {
        store.recordAquaScan(response.classKey, response.isEffectivelyAbstained())
    }

    /** Deliver today's report once. Called by the worker. */
    suspend fun sendDailyReport(): UsageSendOutcome {
        if (store.isReportedToday()) return UsageSendOutcome.ALREADY_SENT
        val inputs = environment.inputs()
        val report = store.prepareReport(inputs) ?: return UsageSendOutcome.ALREADY_SENT
        return when (api.postDaily(report.body)) {
            UsageDailyResult.ACCEPTED -> {
                store.markReported(report)
                UsageSendOutcome.SENT
            }
            UsageDailyResult.RETRY -> UsageSendOutcome.RETRY
            UsageDailyResult.REJECTED -> UsageSendOutcome.REJECTED
        }
    }
}

/** [UsageEnvironment] over the running app. */
class AndroidUsageEnvironment(
    context: Context,
    private val authRepository: AuthRepository,
) : UsageEnvironment {
    private val appContext = context.applicationContext

    override suspend fun inputs(): UsageReportInputs = UsageReportInputs(
        appVersion = BuildConfig.VERSION_NAME,
        appBuild = BuildConfig.VERSION_CODE,
        androidApi = Build.VERSION.SDK_INT,
        signedIn = signedIn(),
        locale = UsageLedger.localeBucket(LocaleHelper.getSavedLanguage(appContext)),
        installTimes = installTimes(),
    )

    /** Signed in or not, nothing more. A worker may run while the process is
     *  still restoring the session, so wait briefly for that to settle. */
    private suspend fun signedIn(): Boolean {
        val settled = withTimeoutOrNull(AUTH_SETTLE_TIMEOUT_MS) {
            authRepository.state.first { it !is AuthState.Restoring }
        } ?: authRepository.state.value
        return when (settled) {
            is AuthState.Authenticated -> true
            is AuthState.Unavailable -> settled.lastAuthenticated != null
            else -> false
        }
    }

    private fun installTimes(): InstallTimes? = runCatching {
        val info = packageInfo()
        InstallTimes(info.firstInstallTime, info.lastUpdateTime)
    }.getOrNull()

    private fun packageInfo(): PackageInfo {
        val packageManager = appContext.packageManager
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.getPackageInfo(appContext.packageName, PackageManager.PackageInfoFlags.of(0L))
        } else {
            @Suppress("DEPRECATION")
            packageManager.getPackageInfo(appContext.packageName, 0)
        }
    }

    private companion object {
        const val AUTH_SETTLE_TIMEOUT_MS = 10_000L
    }
}
