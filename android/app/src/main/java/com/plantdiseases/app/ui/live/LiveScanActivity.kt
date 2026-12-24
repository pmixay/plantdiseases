package com.plantdiseases.app.ui.live

import android.Manifest
import android.app.Dialog
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.view.HapticFeedbackConstants
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.StringRes
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.isInvisible
import androidx.core.view.isVisible
import androidx.core.view.updatePadding
import androidx.lifecycle.lifecycleScope
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.repository.ForumRepository
import com.plantdiseases.app.data.repository.LiveModelRepository
import com.plantdiseases.app.data.repository.LiveModels
import com.plantdiseases.app.data.repository.LiveScanRepository
import com.plantdiseases.app.data.repository.ScanRepository
import com.plantdiseases.app.databinding.ActivityLiveScanBinding
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.live.ArCoreCapability
import com.plantdiseases.app.util.live.ArCoreSessionController
import com.plantdiseases.app.util.live.ArCoreStartResult
import com.plantdiseases.app.util.live.ArCoreSupport
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.LiveReview
import com.plantdiseases.app.util.live.LiveSessionHolder
import com.plantdiseases.app.util.live.LiveSessionReport
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The camera screen of the live scan. The camera, the detector and the check of the account start
 * together, and only a finished pass waits for the account. Leaving the screen before the pass is
 * finished drops its photos: nothing was sent and nothing was counted.
 */
@AndroidEntryPoint
class LiveScanActivity : AppCompatActivity() {
    private enum class Stage {
        /** Nothing runs. [startIfReady] can begin a pass. */
        IDLE,
        RUNNING,

        /** The pass is over. Its photos wait for the next page. */
        FINISHING,

        /** A [Problem] is on screen, and only the person can start again. */
        STOPPED,
    }

    private enum class Problem(@StringRes val title: Int, @StringRes val body: Int, @StringRes val action: Int) {
        PERMISSION(R.string.camera_permission_needed, R.string.live_scan_permission_body, R.string.grant_permission),
        SETTINGS(R.string.camera_permission_needed, R.string.live_scan_permission_settings, R.string.live_scan_open_settings),
        NO_FINDER(R.string.live_scan_no_finder_title, R.string.live_scan_no_finder_body, R.string.retry),
        CAMERA(R.string.camera_error, R.string.live_scan_camera_body, R.string.retry),
        OFFLINE(R.string.live_scan_offline_title, R.string.live_scan_offline_body, R.string.retry),
    }

    @Inject lateinit var forum: ForumRepository

    @Inject lateinit var liveModels: LiveModelRepository

    @Inject lateinit var liveScans: LiveScanRepository

    @Inject lateinit var auth: AuthRepository

    @Inject lateinit var scans: ScanRepository

    private lateinit var binding: ActivityLiveScanBinding
    private lateinit var camera: LiveScanController
    private var stage = Stage.IDLE
    private var problem: Problem? = null
    private var resumed = false

    /** Who opened this screen, null until the stored account is read. Nobody else gets its photos. */
    private var owner: LiveOwner? = null
    private val plantId get() = if (intent.hasExtra(EXTRA_PLANT_ID)) intent.getLongExtra(EXTRA_PLANT_ID, 0L) else null
    private var access: Job? = null
    private var admitted = false

    /** Not the same as [admitted]: the metrics stay with admins when the scan is for everybody. */
    private var seesReport = false
    private var askedForCamera = false
    private var deniedForGood = false

    private var arMode = false
    private var arSupport = ArCoreSupport.TRANSIENT
    private var installAsked = false

    private var startup: Job? = null
    private var lastFrame: LiveFrame? = null
    private var progress: ArProgress? = null
    private var light: Hint? = null
    private var line = LineHold()
    private var report: LiveSessionReport? = null
    private var torchOn = false
    private var interrupted = false
    private var finished: LiveReview? = null
    private var dialog: Dialog? = null

    private val requestCamera = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        // Android stops showing its dialog after a second refusal. Only the settings help then.
        deniedForGood = !granted && !shouldShowRequestPermissionRationale(Manifest.permission.CAMERA)
        startIfReady()
    }

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        askedForCamera = savedInstanceState?.getBoolean(ASKED_FOR_CAMERA) ?: false
        binding = ActivityLiveScanBinding.inflate(layoutInflater)
        setContentView(binding.root)
        // Two camera surfaces lie behind this window. Without an order the empty one of the 2D camera
        // can end up on top when Android makes both anew.
        binding.liveAr.setZOrderMediaOverlay(true)
        setUpWindow()
        camera = LiveScanController(
            activity = this,
            previewView = binding.livePreview,
            onFrame = ::onFrame,
            onSample = ::onSample,
            onError = ::onCameraError,
            onAr = ::onArProgress,
        )
        binding.liveOverlay.connect(
            motion = { camera.motion },
            marks = { camera.marks() },
            onTap = { leaf, x, y -> camera.tap(leaf, x, y) },
            onZoom = { factor -> camera.zoomBy(factor) },
        )
        binding.livePanel.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateCameraSpace() }
        binding.liveTop.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateCameraSpace() }
        binding.liveClose.setOnClickListener { finish() }
        binding.liveMode.setOnClickListener { askForMode(!arMode) }
        binding.liveTorch.setOnClickListener { setTorch(!torchOn) }
        binding.liveCentre.setOnClickListener { camera.recentre() }
        binding.liveCheck.setOnClickListener { finishPass() }
        binding.liveProblemAction.setOnClickListener { solve() }
        binding.liveInfo.setOnClickListener { binding.liveMetrics.isVisible = !binding.liveMetrics.isVisible }
        binding.liveShare.setOnClickListener {
            val current = report
            if (current != null && seesReport) shareLiveReport(current) { resumed && seesReport && isSameAccount() }
        }
        clearPass()
        lifecycleScope.launch {
            auth.state.collect { state ->
                settle(state)
                if (owner != null && !isSameAccount()) finish()
            }
        }
    }

    private fun settle(state: AuthState) {
        if (owner != null) return
        owner = LiveOwner.of(state) ?: return
        startIfReady()
    }

    private fun setUpWindow() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        WindowCompat.getInsetsController(window, binding.root).apply {
            isAppearanceLightStatusBars = false
            isAppearanceLightNavigationBars = false
        }
        window.isNavigationBarContrastEnforced = false
        // The camera gives 30 pictures a second. Drawing outlines 120 times a second only heats the phone.
        window.attributes = window.attributes.apply { preferredRefreshRate = 60f }
        ViewCompat.setOnApplyWindowInsetsListener(binding.liveControls) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            view.updatePadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
    }

    private fun updateCameraSpace() {
        val bottom = if (binding.livePanel.isVisible) binding.livePanel.top else binding.liveControls.height
        binding.liveOverlay.setCameraSpace(binding.liveTop.bottom, bottom)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(ASKED_FOR_CAMERA, askedForCamera)
    }

    override fun onStart() {
        super.onStart()
        checkAccess()
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        if (interrupted) toast(R.string.live_scan_restarted)
        interrupted = false
        startIfReady()
        deliver()
    }

    override fun onPause() {
        resumed = false
        if (stage == Stage.RUNNING) {
            interrupted = !lastFrame?.collected.isNullOrEmpty()
            drop()
        }
        super.onPause()
    }

    override fun onStop() {
        access?.cancel()
        admitted = false
        setSeesReport(false)
        super.onStop()
    }

    override fun onDestroy() {
        finished?.clear()
        finished = null
        dialog?.dismiss()
        camera.release()
        super.onDestroy()
    }

    private fun isSameAccount() = owner?.let { liveScans.isCurrent(it.session) } == true

    /** Access is asked again for every visit, while the camera is already on. */
    private fun checkAccess() {
        if (admitted || access?.isActive == true) return
        access = lifecycleScope.launch {
            var answer = askAccess()
            if (answer == null) {
                delay(ACCESS_RETRY_MS)
                answer = askAccess()
            }
            ensureActive()
            if (answer == null) {
                if (stage == Stage.RUNNING) fail(Problem.OFFLINE) else showProblem(problem ?: Problem.OFFLINE)
            } else if (!answer.canScan) {
                finish()
            } else {
                admitted = true
                setSeesReport(answer.staff.seesLiveReport())
                deliver()
            }
        }
    }

    /** Null while nobody can say: the server does not answer, or the account cannot be read. */
    private suspend fun askAccess(): LiveAccess? {
        auth.restoreIfUnavailable()
        val state = auth.state.first { it != AuthState.Restoring }
        settle(state)
        val open = scans.fetchCapabilities().getOrNull()?.liveScan?.open
        val role = if (state is AuthState.Authenticated) forum.staffMe() else null
        return LiveAccess.decide(owner, state, open, role)
    }

    private fun setSeesReport(allowed: Boolean) {
        seesReport = allowed
        binding.liveInfo.isVisible = allowed
        if (!allowed) binding.liveMetrics.isVisible = false
    }

    private fun hasCameraPermission() =
        ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private fun startIfReady() {
        if (stage != Stage.IDLE || !resumed || isFinishing || owner == null) return
        if (!hasCameraPermission()) {
            showProblem(if (deniedForGood) Problem.SETTINGS else Problem.PERMISSION)
            if (!askedForCamera) {
                askedForCamera = true
                requestCamera.launch(Manifest.permission.CAMERA)
            }
            return
        }
        showProblem(null)
        clearPass()
        // Without a session either the AR install screen is opening, or the scan is on already in 2D.
        val core = if (arMode) {
            openAr() ?: return
        } else {
            null
        }
        stage = Stage.RUNNING
        binding.livePreview.isInvisible = arMode
        binding.liveOverlay.start()
        // The models are checked while the camera opens. The detector joins the running picture.
        val models = lifecycleScope.async { prepareModels() }
        if (core != null) {
            camera.startAr(models, core, binding.liveAr)
        } else {
            camera.start(models)
        }
        startup = lifecycleScope.launch { watchStart(models) }
    }

    private suspend fun prepareModels(): LiveModels? = try {
        liveModels.prepare(applicationContext)
    } catch (error: CancellationException) {
        throw error
    } catch (_: Exception) {
        null
    }

    /** The camera shows a picture at once, so without this a detector that never comes looks like bad leaves. */
    private suspend fun watchStart(models: Deferred<LiveModels?>) {
        val quick = withTimeoutOrNull(DOWNLOAD_NOTICE_MS) {
            models.join()
            true
        }
        if (quick == null) showLine(R.string.live_scan_downloading)
        if (models.await() == null) {
            fail(Problem.NO_FINDER)
            return
        }
        if (lastFrame == null) showLine(R.string.live_scan_preparing)
        delay(FIRST_FRAME_MS)
        if (lastFrame != null) return
        if (arMode) leaveAr() else fail(Problem.NO_FINDER)
    }

    /** Null while ARCore is being installed, and when it cannot run and the scan goes on in 2D. */
    private fun openAr(): ArCoreSessionController? {
        val core = ArCoreSessionController(this)
        val outcome = core.start(userRequestedInstall = !installAsked)
        if (outcome == ArCoreStartResult.STARTED) return core
        core.close()
        if (outcome == ArCoreStartResult.NEEDS_INSTALL && !installAsked) {
            // The install screen covers this one. The next onResume tries again, without asking.
            installAsked = true
            showLine(R.string.live_scan_ar_install)
            return null
        }
        leaveAr()
        return null
    }

    private fun leaveAr() {
        toast(R.string.live_scan_ar_failed)
        setMode(ar = false)
    }

    private fun askForMode(ar: Boolean) {
        if (stage == Stage.FINISHING) return
        if (lastFrame?.collected.isNullOrEmpty()) {
            setMode(ar)
            return
        }
        dialog?.dismiss()
        dialog = MaterialAlertDialogBuilder(this)
            .setTitle(R.string.live_scan_start_over_title)
            .setMessage(R.string.live_scan_start_over_body)
            .setPositiveButton(R.string.live_scan_again) { _, _ -> setMode(ar) }
            .setNegativeButton(R.string.cancel, null)
            .show()
    }

    private fun setMode(ar: Boolean) {
        if (stage == Stage.FINISHING) return
        drop()
        arMode = ar
        installAsked = false
        startIfReady()
    }

    private fun onFrame(frame: LiveFrame) {
        if (stage != Stage.RUNNING) return
        val before = lastFrame
        lastFrame = frame
        binding.liveOverlay.showLive(frame)
        showCollected(frame)
        // Nothing is sent while the person is asked whether to start over. A complete frame comes again.
        if (frame.complete && frame.collected.isNotEmpty() && dialog?.isShowing != true) {
            finishPass()
            return
        }
        showAdvice(urgent = before == null || before.lockedId != frame.lockedId)
        if (frame.collected.size > (before?.collected?.size ?: 0)) {
            binding.root.performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
        }
    }

    private fun showCollected(frame: LiveFrame) {
        binding.liveSlots.show(frame.goal, frame.collected)
        val count = frame.collected.size
        binding.liveCheck.isVisible = count > 0
        if (count == 0) return
        val text = resources.getQuantityString(R.plurals.live_scan_check, count, count)
        if (binding.liveCheck.text.toString() != text) binding.liveCheck.text = text
    }

    private fun onArProgress(next: ArProgress) {
        if (stage != Stage.RUNNING || !arMode) return
        progress = next
        // Without tracking the direction is unknown, but a centre that was set stays.
        if (next.needsAnchor || next.current != null) binding.liveCentre.isVisible = !next.needsAnchor
        binding.liveOverlay.showDirections(next)
        showAdvice()
    }

    private fun onSample(sample: LiveScanController.Sample) {
        if (stage != Stage.RUNNING) return
        if (sample.models == LiveScanController.Models.NONE) {
            fail(Problem.NO_FINDER)
            return
        }
        report = sample.metrics
        light = sample.hint?.takeIf { it == Hint.MORE_LIGHT || it == Hint.REDUCE_GLARE }
        showAdvice()
        // ARCore answers the first question later, so ask again until it knows.
        showModes()
        binding.liveTorch.isVisible = !arMode && camera.hasTorch
        if (seesReport) binding.liveDebug.text = metricsText(sample)
    }

    private fun showModes() {
        if (arSupport == ArCoreSupport.TRANSIENT) arSupport = ArCoreCapability.check(this)
        binding.liveMode.isVisible = problem == null &&
            (arMode || arSupport == ArCoreSupport.SUPPORTED || arSupport == ArCoreSupport.NEEDS_INSTALL)
        binding.liveMode2d.isSelected = !arMode
        binding.liveModeAr.isSelected = arMode
        binding.liveMode.contentDescription = getString(if (arMode) R.string.live_scan_use_2d else R.string.live_scan_use_ar)
    }

    private fun setTorch(on: Boolean) {
        torchOn = on
        camera.torch(on)
        showTorch()
    }

    private fun showTorch() {
        binding.liveTorch.setImageResource(if (torchOn) R.drawable.ic_flash_on else R.drawable.ic_flash_off)
        binding.liveTorch.contentDescription = getString(if (torchOn) R.string.live_scan_light_off else R.string.live_scan_light_on)
    }

    private fun showAdvice(urgent: Boolean = false) {
        val frame = lastFrame ?: return
        binding.liveBusy.isVisible = false
        val wanted = liveLine(frame, progress.takeIf { arMode }, light)
        setLine(line.next(wanted, SystemClock.elapsedRealtime(), urgent))
    }

    /** What the screen waits for, with a turning circle. */
    private fun showLine(@StringRes text: Int) {
        binding.liveBusy.isVisible = true
        setLine(text)
    }

    /** The line is read aloud when it changes, so it is only set when it does. */
    private fun setLine(@StringRes text: Int) {
        val next = getString(text)
        if (binding.liveHint.text.toString() != next) binding.liveHint.text = next
    }

    private fun onCameraError() {
        if (stage != Stage.RUNNING) return
        if (arMode) leaveAr() else fail(Problem.CAMERA)
    }

    /**
     * Ends the pass with the leaves collected so far, for the button and for a complete pass. Both
     * mean that the person agreed to the sentence on screen about what is sent.
     */
    private fun finishPass() {
        if (stage != Stage.RUNNING || lastFrame?.collected.isNullOrEmpty()) return
        stage = Stage.FINISHING
        startup?.cancel()
        binding.root.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
        binding.liveOverlay.freeze()
        binding.liveCheck.isEnabled = false
        binding.liveMode.isVisible = false
        binding.liveTorch.isVisible = false
        binding.liveCentre.isVisible = false
        showLine(R.string.live_scan_opening)
        camera.finish { review ->
            if (review == null || review.frames.isEmpty()) {
                // Nothing in it can be sent. Collecting again is better than an empty page.
                review?.clear()
                toast(R.string.live_scan_restarted)
                drop()
                startIfReady()
            } else {
                finished = review
                deliver()
            }
        }
    }

    /** Hands the pass over once, when this screen is in front and the account is known to be allowed. */
    private fun deliver() {
        val review = finished ?: return
        val passOwner = owner ?: return
        if (!resumed || isFinishing || !isSameAccount()) return
        if (!admitted) {
            // Usually the answer is on its way. If there was none, ask again.
            checkAccess()
            return
        }
        finished = null
        LiveSessionHolder.publish(review, passOwner.session, plantId)
        startActivity(LiveResultActivity.intent(this, review.passId, plantId))
        finish()
    }

    /** Ends the pass without sending anything. */
    private fun drop() {
        startup?.cancel()
        dialog?.dismiss()
        camera.stop()
        stage = Stage.IDLE
        clearPass()
    }

    private fun clearPass() {
        lastFrame = null
        progress = null
        light = null
        report = null
        line = LineHold()
        torchOn = false
        binding.liveOverlay.clear()
        binding.liveSlots.show(0, emptyList())
        binding.liveCheck.isVisible = false
        binding.liveCheck.isEnabled = true
        binding.liveCentre.isVisible = false
        binding.liveTorch.isVisible = false
        binding.liveDebug.text = null
        showTorch()
        showModes()
        showLine(R.string.live_scan_preparing)
    }

    private fun fail(reason: Problem) {
        drop()
        stage = Stage.STOPPED
        showProblem(reason)
    }

    /** The card takes the place of the panel. A finished pass keeps its photos behind it. */
    private fun showProblem(next: Problem?) {
        problem = next
        binding.liveProblem.isVisible = next != null
        binding.livePanel.isVisible = next == null
        if (next == null) return
        binding.liveMode.isVisible = false
        binding.liveProblemTitle.setText(next.title)
        binding.liveProblemBody.setText(next.body)
        binding.liveProblemAction.setText(next.action)
    }

    private fun solve() {
        when (problem) {
            null -> Unit
            Problem.PERMISSION -> requestCamera.launch(Manifest.permission.CAMERA)
            Problem.SETTINGS -> startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)),
            )
            Problem.NO_FINDER, Problem.CAMERA, Problem.OFFLINE -> {
                showProblem(null)
                if (stage == Stage.STOPPED) stage = Stage.IDLE
                checkAccess()
                startIfReady()
            }
        }
    }

    private fun toast(@StringRes text: Int) = Toast.makeText(this, text, Toast.LENGTH_SHORT).show()

    private fun metricsText(sample: LiveScanController.Sample): String {
        val metrics = sample.metrics
        val camera = getString(
            R.string.live_scan_debug,
            metrics.fps,
            metrics.meanAnalysisMs,
            metrics.thermalStatus,
            sample.visible,
        )
        if (!metrics.inference) return camera
        val models = getString(
            R.string.live_scan_debug_models,
            metrics.inputSize,
            metrics.delegate,
            metrics.peakMemoryMb ?: 0,
            metrics.detectorMs ?: 0.0,
            metrics.aquaMs ?: 0.0,
        )
        val tracks = getString(
            R.string.live_scan_debug_tracks,
            metrics.totalTracks,
            metrics.newIdsPerFrame,
            metrics.viewsPerTrack.joinToString(" / "),
        )
        val speed = getString(
            R.string.live_scan_debug_speed,
            metrics.detectorAccelerator ?: metrics.delegate,
            metrics.detectFrameMeanMs ?: metrics.detectorMs ?: 0.0,
            metrics.detectFrameP90Ms ?: metrics.detectorMs ?: 0.0,
            metrics.aquaInferenceMeanMs ?: metrics.aquaMs ?: 0.0,
            metrics.aquaInferenceP90Ms ?: metrics.aquaMs ?: 0.0,
        )
        return listOf(camera, models, tracks, speed).joinToString("\n")
    }

    companion object {
        /** The garden plant this scan will belong to, a Long. */
        const val EXTRA_PLANT_ID = "live_plant_id"
        private const val ASKED_FOR_CAMERA = "asked_for_camera"

        /** Longer than checking installed models takes, so the notice means a download. */
        private const val DOWNLOAD_NOTICE_MS = 3_000L

        /** The first start on a phone also compiles the detector for its graphics chip. */
        private const val FIRST_FRAME_MS = 30_000L
        private const val ACCESS_RETRY_MS = 1_500L

        fun intent(context: Context, plantId: Long? = null): Intent =
            Intent(context, LiveScanActivity::class.java).apply {
                plantId?.let { putExtra(EXTRA_PLANT_ID, it) }
            }
    }
}
