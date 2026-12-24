package com.plantdiseases.app.ui.live

import android.Manifest
import android.animation.ValueAnimator
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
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
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.google.android.material.bottomsheet.BottomSheetBehavior
import com.google.android.material.bottomsheet.BottomSheetDialog
import com.plantdiseases.app.PlantDiseasesApp
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.repository.ForumRepository
import com.plantdiseases.app.data.repository.LiveModelRepository
import com.plantdiseases.app.data.repository.ScanRepository
import com.plantdiseases.app.databinding.ActivityLiveScanBinding
import com.plantdiseases.app.databinding.SheetLiveIntroBinding
import com.plantdiseases.app.util.ConnectivityObserver
import com.plantdiseases.app.util.Haptics
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.live.ArCoreCapability
import com.plantdiseases.app.util.live.ArCoreSessionController
import com.plantdiseases.app.util.live.ArCoreStartResult
import com.plantdiseases.app.util.live.ArCoreSupport
import com.plantdiseases.app.util.live.EndReason
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.LiveReview
import com.plantdiseases.app.util.live.LiveSessionHolder
import com.plantdiseases.app.util.live.LiveSessionReport
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * The live scan. The camera opens first and everything else happens behind its picture. A scan ends
 * by itself and hands its photos to the result page. [LiveStep] lists what else can be on the screen.
 */
@AndroidEntryPoint
class LiveScanActivity : AppCompatActivity() {
    @Inject lateinit var forum: ForumRepository

    @Inject lateinit var liveModels: LiveModelRepository

    @Inject lateinit var scans: ScanRepository

    @Inject lateinit var auth: AuthRepository

    @Inject lateinit var connectivity: ConnectivityObserver

    private lateinit var binding: ActivityLiveScanBinding
    private lateinit var camera: LiveScanController
    private lateinit var services: LiveScanServices
    private lateinit var setup: LiveScanSetup
    private lateinit var intro: LiveIntro
    private val main = Handler(Looper.getMainLooper())
    private var step = LiveStep.PREPARING
    private var preparing: Job? = null
    private var handingOver: Job? = null
    private var sheet: BottomSheetDialog? = null
    private var resumed = false
    private var asked = false
    private var updated = false
    private var installingAr = false
    private var walkOffered = false

    /** The camera is gone. Whatever else goes on, this is what the user has to know. */
    private var cameraFailed = false
    private var account: String? = null

    /** A finished pass until its result page is open. Android does not open one from behind another app. */
    private var waiting: LiveReview? = null
    private val pause = PauseLimit()
    private val expire = Runnable(::dropPass)

    // What the current pass has shown so far.
    private var hints = HintLine()
    private var torch = TorchOffer()
    private var torchOn = false
    private var photos = 0
    private var inView = 0
    private var report: LiveSessionReport? = null

    private val requestCamera = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) {
            advance()
        } else {
            val again = shouldShowRequestPermissionRationale(Manifest.permission.CAMERA)
            show(if (again) LiveStep.NO_PERMISSION else LiveStep.PERMISSION_BLOCKED)
        }
    }

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        binding = ActivityLiveScanBinding.inflate(layoutInflater)
        setContentView(binding.root)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        WindowCompat.getInsetsController(window, binding.root).isAppearanceLightStatusBars = false
        ViewCompat.setOnApplyWindowInsetsListener(binding.root) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        asked = savedInstanceState?.getBoolean(STATE_ASKED) ?: false
        installingAr = savedInstanceState?.getBoolean(STATE_INSTALLING) ?: false
        val scope = (application as PlantDiseasesApp).appScope
        services = LiveScanServices(this, scope, auth, forum, scans, liveModels, connectivity)
        setup = LiveScanSetup(services)
        intro = LiveIntro(this)
        camera = LiveScanController(this, binding.livePreview, Pass())
        bindControls()
        show(LiveStep.PREPARING)
        watchAccount()
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                connectivity.isOnline.collect { online -> if (online && step == LiveStep.OFFLINE) advance() }
            }
        }
    }

    private fun bindControls() {
        binding.liveOverlay.onCameraTouch({ camera.running && step == LiveStep.SCANNING }, camera::pinch, camera::tap)
        binding.liveCameraSpace.addOnLayoutChangeListener { view, _, _, _, _, _, _, _, _ ->
            binding.liveOverlay.setCameraSpace(view.top, view.bottom)
        }
        binding.liveOverlay.addOnLayoutChangeListener { view, _, _, _, _, _, _, _, _ ->
            camera.resizeAr(view.width, view.height, view.display?.rotation ?: 0)
        }
        binding.liveClose.setOnClickListener { finish() }
        binding.liveTitle.setOnClickListener { showIntro() }
        binding.liveTorch.setOnClickListener { switchTorch(!torchOn) }
        binding.liveWalk.setOnClickListener { if (camera.inAr) leaveWalk() else startWalk(afterInstall = false) }
        binding.liveInfo.setOnClickListener {
            binding.liveDebug.isVisible = !binding.liveDebug.isVisible
            camera.watched = binding.liveDebug.isVisible
        }
        binding.liveShare.setOnClickListener {
            report?.let { current -> shareLiveReport(current) { resumed && setup.staff.admitsLiveScan() } }
        }
        binding.liveAction.setOnClickListener { act() }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(STATE_ASKED, asked)
        outState.putBoolean(STATE_INSTALLING, installingAr)
    }

    private fun currentSession() = when (val state = auth.state.value) {
        is AuthState.Authenticated -> state.session.sessionId
        is AuthState.Unavailable -> state.lastAuthenticated?.session?.sessionId
        else -> null
    }

    /** A scan of a closed server belongs to the staff account that opened it. An open one survives a sign-out. */
    private fun watchAccount() {
        lifecycleScope.launch {
            var known = false
            auth.state.collect { state ->
                if (state == AuthState.Restoring) return@collect
                val session = currentSession()
                val changed = known && session != account
                known = true
                account = session
                if (!changed) return@collect
                binding.liveInfo.isVisible = false
                binding.liveDebug.isVisible = false
                camera.watched = false
                if (services.open()) {
                    lookUpStaff()
                } else {
                    dropPass()
                    preparing?.cancel()
                    preparing = null
                    updated = false
                    show(LiveStep.PREPARING)
                    advance()
                }
            }
        }
    }

    private fun lookUpStaff() {
        lifecycleScope.launch { binding.liveInfo.isVisible = setup.lookUpStaff().admitsLiveScan() }
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        main.removeCallbacks(expire)
        if (!pause.resumed(SystemClock.elapsedRealtime())) dropPass()
        waiting?.let(::showResult)
        follow()
        if (step.way == null || step.retriesOnReturn) advance()
        if (installingAr) startWalk(afterInstall = true)
    }

    override fun onPause() {
        resumed = false
        switchTorch(false)
        follow()
        pause.paused(SystemClock.elapsedRealtime())
        // The photos do not stay in memory for longer, whether or not the user comes back.
        main.postDelayed(expire, PauseLimit.KEEP_MS)
        super.onPause()
    }

    /** The pass looks at pictures only while nothing covers them. */
    private fun follow() {
        if (resumed && sheet == null) camera.resume() else camera.pause()
    }

    private fun hasCameraPermission() =
        ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    /** Does whatever comes next: permission, camera, access, models, pass. Safe to call at any time. */
    private fun advance() {
        if (!resumed || isFinishing) return
        if (!hasCameraPermission()) {
            dropPass()
            if (asked) {
                if (step != LiveStep.PERMISSION_BLOCKED) show(LiveStep.NO_PERMISSION)
            } else {
                asked = true
                show(LiveStep.NO_PERMISSION)
                requestCamera.launch(Manifest.permission.CAMERA)
            }
            return
        }
        if (cameraFailed) {
            cameraFailed = false
            show(if (camera.running) LiveStep.SCANNING else LiveStep.PREPARING)
        }
        camera.openCamera()
        if (!intro.seen) showIntro()
        if (preparing?.isActive == true || camera.running || step == LiveStep.FINISHING) return
        preparing = lifecycleScope.launch {
            show(LiveStep.PREPARING)
            val blocked = setup.access() ?: setup.models { show(LiveStep.DOWNLOADING) }
            if (blocked != null) return@launch show(blocked)
            begin()
        }
    }

    private suspend fun begin() {
        val large = liveModels.installed(applicationContext, LiveScanController.AR_INPUT_SIZE)
        resetPass()
        camera.begin(LiveGraphs(INPUT_SIZE, large))
        if (updated) return
        updated = true
        if (setup.staff == null) lookUpStaff() else binding.liveInfo.isVisible = setup.staff.admitsLiveScan()
        lifecycleScope.launch {
            offerWalk()
            if (setup.update()) {
                offerWalk()
            } else {
                dropPass()
                camera.openCamera()
                show(LiveStep.CLOSED)
            }
        }
    }

    private fun resetPass() {
        hints = HintLine()
        torch = TorchOffer()
        photos = 0
        inView = 0
        report = null
        binding.liveDebugText.text = null
        binding.liveShare.isVisible = false
        binding.liveOverlay.show(emptyList())
        binding.liveRing.setProgressCompat(0, false)
        binding.liveCount.text = null
        binding.liveCount.contentDescription = null
        binding.liveFlagged.isVisible = false
        binding.liveNote.isVisible = intro.showsPrivacy
    }

    /** Forgets the photos of this pass. What comes next is up to the caller. */
    private fun dropPass() {
        camera.drop()
        handingOver?.cancel()
        waiting?.clear()
        waiting = null
        if (step == LiveStep.SCANNING || step == LiveStep.FINISHING) {
            resetPass()
            show(LiveStep.PREPARING)
        }
        showWalk()
    }

    private fun show(next: LiveStep) {
        step = if (cameraFailed && next.way == null) LiveStep.CAMERA_FAILED else next
        val scanning = step == LiveStep.SCANNING
        binding.root.keepScreenOn = step.awake
        setHint(step.text)
        binding.liveBusy.isVisible = step.busy
        binding.liveProgress.isVisible = scanning
        binding.liveWalk.isVisible = scanning && walkOffered
        if (!scanning) {
            binding.liveFlagged.isVisible = false
            binding.liveTorch.isVisible = false
            switchTorch(false)
        }
        showAction()
    }

    private fun showAction() {
        val label = step.way?.label ?: R.string.live_scan_finish.takeIf { step == LiveStep.SCANNING && photos > 0 }
        binding.liveAction.isVisible = label != null
        if (label != null) binding.liveAction.setText(label)
    }

    private fun setHint(@StringRes text: Int) {
        val line = getString(text)
        // The line is a live region: setting the same text again would make TalkBack repeat it.
        if (binding.liveHint.text.toString() != line) binding.liveHint.text = line
    }

    private fun act() {
        when (step.way) {
            LiveWay.GRANT -> requestCamera.launch(Manifest.permission.CAMERA)
            LiveWay.SETTINGS -> openSettings()
            LiveWay.RETRY, LiveWay.AGAIN -> {
                if (!cameraFailed) show(LiveStep.PREPARING)
                advance()
            }
            LiveWay.CLOSE -> finish()
            null -> if (step == LiveStep.SCANNING && photos > 0) end(EndReason.USER)
        }
    }

    private fun openSettings() {
        val settings = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))
        runCatching { startActivity(settings) }.onFailure { requestCamera.launch(Manifest.permission.CAMERA) }
    }

    private fun showIntro() {
        if (sheet != null || isFinishing) return
        intro.seen = true
        val content = SheetLiveIntroBinding.inflate(layoutInflater)
        val dialog = BottomSheetDialog(this)
        dialog.setContentView(content.root)
        dialog.behavior.state = BottomSheetBehavior.STATE_EXPANDED
        dialog.behavior.skipCollapsed = true
        content.liveIntroStart.setOnClickListener { dialog.dismiss() }
        dialog.setOnDismissListener {
            sheet = null
            follow()
        }
        sheet = dialog
        follow()
        dialog.show()
    }

    private fun switchTorch(on: Boolean) {
        if (on == torchOn) return
        torchOn = on
        camera.setTorch(on)
        showTorch()
    }

    private fun showTorch() {
        binding.liveTorch.isActivated = torchOn
        binding.liveTorch.setImageResource(if (torchOn) R.drawable.ic_flash_on else R.drawable.ic_flash_off)
        binding.liveTorch.contentDescription =
            getString(if (torchOn) R.string.live_scan_torch_off else R.string.live_scan_torch_on)
    }

    /** ARCore answers late on its first call, and the walk needs the larger graph. */
    private suspend fun offerWalk() {
        var support = ArCoreCapability.check(this)
        repeat(AR_CHECKS) {
            if (support != ArCoreSupport.TRANSIENT) return@repeat
            delay(AR_CHECK_MS)
            support = ArCoreCapability.check(this)
        }
        val possible = support == ArCoreSupport.SUPPORTED || support == ArCoreSupport.NEEDS_INSTALL
        walkOffered = possible && liveModels.installed(applicationContext, LiveScanController.AR_INPUT_SIZE)
        binding.liveWalk.isVisible = walkOffered && step == LiveStep.SCANNING
    }

    /** A walk is a new pass: its photos belong to places in space, which the ordinary scan does not know. */
    private fun startWalk(afterInstall: Boolean) {
        if (!camera.running || step != LiveStep.SCANNING) {
            // Installing took longer than a pass waits. The button is there for another try.
            installingAr = false
            return
        }
        val session = ArCoreSessionController(this)
        val outcome = session.start(userRequestedInstall = !afterInstall)
        installingAr = outcome == ArCoreStartResult.NEEDS_INSTALL && !afterInstall
        if (outcome != ArCoreStartResult.STARTED) {
            session.close()
            // While Google Play asks about its AR services the ordinary scan waits below.
            if (!installingAr) toast(R.string.live_scan_fallback)
            return
        }
        resetPass()
        show(LiveStep.PREPARING)
        binding.livePreview.isInvisible = true
        val view = binding.liveOverlay
        camera.beginAr(session, view.width, view.height, view.display?.rotation ?: 0)
        showWalk()
    }

    private fun leaveWalk() {
        switchTorch(false)
        camera.leaveAr()
        showWalk()
    }

    private fun showWalk() {
        val walking = camera.inAr
        // The last AR picture would hide the camera preview.
        if (!walking && binding.livePreview.isInvisible) binding.liveOverlay.showLive(null)
        binding.livePreview.isInvisible = walking
        binding.liveWalk.isActivated = walking
        binding.liveWalk.contentDescription = getString(if (walking) R.string.live_scan_use_2d else R.string.live_scan_use_ar)
    }

    private fun toast(@StringRes text: Int) = Toast.makeText(this, text, Toast.LENGTH_SHORT).show()

    private inner class Pass : LiveScanController.Screen {
        override fun onModels(usable: Boolean) {
            if (usable) return show(LiveStep.SCANNING)
            camera.drop()
            backToPreview()
            show(LiveStep.MODEL_FAILED)
        }

        override fun onShot(shot: LiveShot) {
            binding.liveOverlay.showLive(shot.frame, shot.picture, shot.walk)
            if (step != LiveStep.SCANNING) return
            val now = SystemClock.elapsedRealtime()
            setHint(hints.next(now, shot))
            val dark = shot.light == Hint.MORE_LIGHT || shot.frame?.hint == Hint.MORE_LIGHT
            binding.liveTorch.isVisible = torch.update(now, dark) && camera.hasTorch
            shot.frame?.let(::showProgress)
        }

        override fun onSample(report: LiveSessionReport) {
            this@LiveScanActivity.report = report
            binding.liveDebugText.text = debugText(report)
            binding.liveShare.isVisible = true
        }

        override fun onArLost() {
            torchOn = false
            showTorch()
            showWalk()
            toast(R.string.live_scan_fallback)
        }

        override fun onCameraError() {
            cameraFailed = true
            // A finished scan no longer needs the camera, and a step with its own button says enough.
            if (step.way == null && step != LiveStep.FINISHING) show(LiveStep.CAMERA_FAILED)
        }

        override fun onPassError() {
            resetPass()
            backToPreview()
            show(LiveStep.PASS_FAILED)
        }
    }

    /** The camera picture stays behind the text also after a walk around the plant. */
    private fun backToPreview() {
        showWalk()
        camera.openCamera()
    }

    private fun showProgress(frame: LiveFrame) {
        inView = frame.leaves.size
        if (frame.photos > photos) {
            Haptics.light(this)
            photos = frame.photos
            showAction()
        }
        binding.liveRing.setProgressCompat((frame.progress * 100).toInt(), ValueAnimator.areAnimatorsEnabled())
        binding.liveCount.text = frame.finishedLeaves.toString()
        binding.liveCount.contentDescription =
            getString(R.string.live_scan_leaf_progress, frame.finishedLeaves, maxOf(frame.target, frame.finishedLeaves))
        binding.liveFlagged.isVisible = frame.flagged > 0
        if (frame.flagged > 0) {
            binding.liveFlagged.text = resources.getQuantityString(R.plurals.live_scan_flagged, frame.flagged, frame.flagged)
        }
        frame.endReason?.let(::end)
    }

    private fun debugText(metrics: LiveSessionReport): String = buildList {
        add(getString(R.string.live_scan_debug, metrics.fps, metrics.meanAnalysisMs, metrics.thermalStatus, inView))
        if (metrics.inference) {
            add(
                getString(
                    R.string.live_scan_debug_models,
                    metrics.inputSize,
                    metrics.delegate,
                    metrics.peakMemoryMb ?: 0,
                    metrics.detectorMs ?: 0.0,
                    metrics.aquaMs ?: 0.0,
                ),
            )
            add(
                getString(
                    R.string.live_scan_debug_tracks,
                    metrics.totalTracks,
                    metrics.newIdsPerFrame,
                    metrics.viewsPerTrack.joinToString(" / "),
                ),
            )
            add(
                getString(
                    R.string.live_scan_debug_speed,
                    metrics.detectorAccelerator ?: metrics.delegate,
                    metrics.detectFrameMeanMs ?: metrics.detectorMs ?: 0.0,
                    metrics.detectFrameP90Ms ?: metrics.detectorMs ?: 0.0,
                    metrics.aquaInferenceMeanMs ?: metrics.aquaMs ?: 0.0,
                    metrics.aquaInferenceP90Ms ?: metrics.aquaMs ?: 0.0,
                ),
            )
        }
        metrics.fallbackReason?.let { add(it) }
    }.joinToString("\n")

    private fun end(reason: EndReason) {
        Haptics.success(this)
        show(LiveStep.FINISHING)
        camera.finish(reason) { review -> if (step == LiveStep.FINISHING) showResult(review) else review?.clear() }
    }

    /** The account that pays is the one signed in now. A guest scans without one. */
    private fun showResult(review: LiveReview?) {
        if (review == null || review.frames.isEmpty()) {
            review?.clear()
            resetPass()
            backToPreview()
            show(LiveStep.NO_PHOTOS)
            return
        }
        waiting = review
        handingOver?.cancel()
        handingOver = lifecycleScope.launch {
            services.accountSettled()
            if (!resumed) return@launch
            waiting = null
            val plant = intent.getLongExtra(EXTRA_PLANT_ID, 0L).takeIf { it > 0L }
            LiveSessionHolder.publish(review, currentSession(), plant)
            val opened = runCatching { startActivity(LiveResultActivity.intent(this@LiveScanActivity, review.passId)) }
            if (opened.isSuccess) {
                intro.scanned()
                finish()
            } else {
                LiveSessionHolder.find(review.passId)?.let(LiveSessionHolder::close)
                resetPass()
                backToPreview()
                show(LiveStep.PASS_FAILED)
            }
        }
    }

    override fun onDestroy() {
        main.removeCallbacks(expire)
        sheet?.dismiss()
        waiting?.clear()
        camera.release()
        super.onDestroy()
    }

    companion object {
        /** The garden plant whose page opened the scan. The result attaches to it by itself. */
        const val EXTRA_PLANT_ID = "plant_id"
        private const val STATE_ASKED = "asked"
        private const val STATE_INSTALLING = "installing_ar"
        private const val INPUT_SIZE = 320
        private const val AR_CHECKS = 10
        private const val AR_CHECK_MS = 300L

        fun intent(context: Context, plantId: Long? = null): Intent =
            Intent(context, LiveScanActivity::class.java).apply { plantId?.let { putExtra(EXTRA_PLANT_ID, it) } }
    }
}
