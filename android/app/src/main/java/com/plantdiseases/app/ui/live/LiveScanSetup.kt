package com.plantdiseases.app.ui.live

import android.content.Context
import androidx.annotation.StringRes
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.model.StaffMe
import com.plantdiseases.app.data.repository.ForumRepository
import com.plantdiseases.app.data.repository.LiveModelRepository
import com.plantdiseases.app.data.repository.ScanRepository
import com.plantdiseases.app.util.AquaClassifier
import com.plantdiseases.app.util.ConnectivityObserver
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull

/** What the button of the bottom card does while no scan runs. */
internal enum class LiveWay(@StringRes val label: Int) {
    GRANT(R.string.grant_permission),
    SETTINGS(R.string.live_scan_open_settings),
    RETRY(R.string.retry),
    AGAIN(R.string.live_scan_again),
    CLOSE(R.string.close),
}

/**
 * Every situation of the scan screen. Each has a text, and either a button or an end of its own: a
 * [busy] step always leads to another one. The close button is there in all of them.
 */
internal enum class LiveStep(@StringRes val text: Int, val way: LiveWay? = null) {
    PREPARING(R.string.live_scan_loading),
    DOWNLOADING(R.string.live_scan_downloading),
    SCANNING(R.string.live_scan_ready),
    FINISHING(R.string.live_scan_done),
    NO_PERMISSION(R.string.camera_permission_needed, LiveWay.GRANT),

    /** Android no longer shows its question, so only the settings help. */
    PERMISSION_BLOCKED(R.string.live_scan_camera_blocked, LiveWay.SETTINGS),
    CAMERA_FAILED(R.string.live_scan_camera_failed, LiveWay.RETRY),

    /** Starts by itself when the network is back. */
    OFFLINE(R.string.live_scan_offline, LiveWay.RETRY),
    NO_SERVER(R.string.live_scan_no_server, LiveWay.RETRY),

    /** The server offers no model right now. */
    NO_MODEL(R.string.live_scan_unavailable, LiveWay.RETRY),
    MODEL_FAILED(R.string.live_scan_unsupported, LiveWay.RETRY),

    /** The server does not let this person scan. Another try does not help. */
    CLOSED(R.string.live_scan_unavailable, LiveWay.CLOSE),
    NO_PHOTOS(R.string.live_scan_no_selection, LiveWay.AGAIN),
    PASS_FAILED(R.string.live_scan_interrupted, LiveWay.AGAIN),
    ;

    val busy get() = way == null && this != SCANNING

    /** Coming back to the screen is a reason to try again without a tap. */
    val retriesOnReturn
        get() = this in setOf(NO_PERMISSION, PERMISSION_BLOCKED, CAMERA_FAILED, OFFLINE, NO_SERVER)

    /** The phone may not go dark while the user holds it in front of a plant or waits for the models. */
    val awake get() = way == null
}

internal interface LiveScanSource {
    /** The server's last known answer: everyone may scan. */
    fun open(): Boolean

    /** Waits for the account of the last session. False: it is still unknown after a fair wait. */
    suspend fun accountSettled(): Boolean

    /** The staff role, or null for a guest. */
    suspend fun staff(): Result<StaffMe>?

    /** Asks the server again whether everyone may scan. */
    suspend fun askOpen(): Result<Boolean>

    fun online(): Boolean

    /** Everything a pass needs is on the phone and verified. */
    suspend fun installed(): Boolean

    /** Fetches what a pass needs. False: the server has nothing to offer. */
    suspend fun download(): Result<Boolean>

    /** Brings the installed models up to date for the next pass. */
    suspend fun update(): Result<Boolean>
}

/** Decides whether a pass can start. The camera is on the screen already while this runs. */
internal class LiveScanSetup(private val source: LiveScanSource) {
    /** Known once the role was looked up, for the staff panel. */
    var staff: StaffMe? = null
        private set

    /** Null: this person may scan. */
    suspend fun access(): LiveStep? {
        if (source.open()) return null
        // While the account is being restored a closed server sees only a guest.
        if (!source.accountSettled()) return unreachable()
        val role = source.staff()
        staff = role?.getOrNull()
        if (staff.admitsLiveScan()) return null
        val open = source.askOpen().getOrElse { return unreachable() }
        return when {
            open -> null
            role?.isFailure == true -> unreachable()
            else -> LiveStep.CLOSED
        }
    }

    /** Null: the models are on the phone. Only a first scan waits for them. */
    suspend fun models(onDownload: () -> Unit): LiveStep? {
        if (source.installed()) return null
        onDownload()
        source.accountSettled()
        val offered = source.download().getOrElse { return if (refused(it)) LiveStep.CLOSED else unreachable() }
        return if (offered) null else LiveStep.NO_MODEL
    }

    /** Runs behind a pass, for the next one. False: the server has closed the scan for this person. */
    suspend fun update(): Boolean {
        source.accountSettled()
        val error = source.update().exceptionOrNull() ?: return true
        return !refused(error)
    }

    suspend fun lookUpStaff(): StaffMe? {
        if (source.accountSettled()) staff = source.staff()?.getOrNull()
        return staff
    }

    /** A 401 can also be an expired session. Only the server's own answer closes the scan. */
    private suspend fun refused(error: Throwable): Boolean {
        if (!LiveModelRepository.notAllowed(error)) return false
        if (source.askOpen().getOrDefault(true)) return false
        val role = source.staff() ?: return true
        return role.isSuccess && !role.getOrNull().admitsLiveScan()
    }

    private fun unreachable() = if (source.online()) LiveStep.NO_SERVER else LiveStep.OFFLINE
}

internal class LiveScanServices(
    context: Context,
    /** Outlives the screen, so that a download goes on when the user leaves. */
    private val scope: CoroutineScope,
    private val auth: AuthRepository,
    private val forum: ForumRepository,
    private val scans: ScanRepository,
    private val models: LiveModelRepository,
    private val connectivity: ConnectivityObserver,
) : LiveScanSource {
    private val context = context.applicationContext

    override fun open() = LiveAccess.remembered(context).open

    override suspend fun accountSettled(): Boolean =
        withTimeoutOrNull(ACCOUNT_WAIT_MS) { auth.state.first { it != AuthState.Restoring } } != null

    override suspend fun staff(): Result<StaffMe>? = when (auth.state.value) {
        is AuthState.Authenticated, is AuthState.Unavailable -> forum.staffMe()
        else -> null
    }

    override suspend fun askOpen(): Result<Boolean> = scans.fetchCapabilities().map { open() }

    override fun online() = connectivity.lastKnownOnline

    override suspend fun installed() = AquaClassifier.isAvailable(context) && models.installed(context)

    override suspend fun download(): Result<Boolean> = scope.async {
        val detector = models.sync(context)
        when {
            detector.getOrNull() != true -> detector
            AquaClassifier.isAvailable(context) -> detector
            else -> scans.syncAquaModel(context).map { AquaClassifier.isAvailable(context) }
        }
    }.await()

    override suspend fun update(): Result<Boolean> = scope.async {
        val detector = models.sync(context)
        if (detector.isSuccess) {
            models.sync(context, LiveScanController.AR_INPUT_SIZE)
            scans.syncAquaModel(context)
        }
        detector
    }.await()

    private companion object {
        const val ACCOUNT_WAIT_MS = 8_000L
    }
}
