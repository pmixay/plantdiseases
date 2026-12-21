package com.plantdiseases.app.ui.live

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.os.Bundle
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.isVisible
import androidx.lifecycle.lifecycleScope
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.repository.ForumRepository
import com.plantdiseases.app.data.repository.LiveModelRepository
import com.plantdiseases.app.data.repository.ScanRepository
import com.plantdiseases.app.databinding.ActivityLiveScanBinding
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.live.ArCoreCapability
import com.plantdiseases.app.util.live.ArCoreSessionController
import com.plantdiseases.app.util.live.ArCoreStartResult
import com.plantdiseases.app.util.live.ArCoreSupport
import com.plantdiseases.app.util.live.ArDirection
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.CoverageGap
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LiveCoverage
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.LiveSessionHolder
import com.plantdiseases.app.util.live.LiveSessionReport
import com.plantdiseases.app.util.live.ScanType
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

@AndroidEntryPoint
class LiveScanActivity : AppCompatActivity() {
    @Inject lateinit var forum: ForumRepository

    @Inject lateinit var liveModels: LiveModelRepository

    @Inject lateinit var scans: ScanRepository

    @Inject lateinit var auth: AuthRepository

    private lateinit var binding: ActivityLiveScanBinding
    private lateinit var camera: LiveScanController
    private var access: Job? = null
    private var pass: Job? = null
    private var report: LiveSessionReport? = null
    private var owner: String? = null
    private var resumed = false
    private var admitted = false
    private var completed = false
    private var arMode = false
    private var pendingInstall = false
    private var arSupport = ArCoreSupport.TRANSIENT
    private var lastFrame: LiveFrame? = null
    private var canCapture = false
    private var lastProgress: ArProgress? = null

    private val requestCamera = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        startIfReady()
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
        owner = currentSession()
        camera = LiveScanController(
            activity = this,
            previewView = binding.livePreview,
            onArFrame = ::renderAr,
            onFrame = { frame ->
                lastFrame = frame
                binding.liveOverlay.showLive(frame)
                updateProgress(frame, null)
                if (LiveCoverage.complete(frame, null, ar = false)) endPass(covered = true)
            },
            onSample = ::render,
            onError = { if (arMode) fallback() else endPass(R.string.camera_error) },
        )
        binding.liveOverlay.onCameraTap({ camera.running }, camera::tap)
        binding.liveCameraSpace.addOnLayoutChangeListener { view, _, _, _, _, _, _, _, _ ->
            binding.liveOverlay.setCameraSpace(view.top, view.bottom)
        }
        binding.liveOverlay.addOnLayoutChangeListener { view, _, _, _, _, _, _, _, _ ->
            camera.resizeAr(view.width, view.height, view.display?.rotation ?: 0)
        }
        binding.liveMode.setOnClickListener { switchMode(!arMode) }
        binding.liveAnchor.setOnClickListener { camera.requestAnchor() }
        binding.liveClose.setOnClickListener { finish() }
        binding.liveInfo.setOnClickListener { binding.liveDebug.isVisible = !binding.liveDebug.isVisible }
        binding.liveShare.setOnClickListener {
            report?.let { current ->
                shareLiveReport(current) { resumed && admitted && owner == currentSession() && report === current }
            }
        }
        binding.liveAction.setOnClickListener {
            when {
                pass != null -> endPass()
                !hasCameraPermission() -> requestCamera.launch(Manifest.permission.CAMERA)
                else -> {
                    completed = false
                    startIfReady()
                }
            }
        }
        lifecycleScope.launch {
            auth.state.collect {
                if (owner == null || owner != currentSession()) {
                    clearReview()
                    finish()
                }
            }
        }
    }

    private fun currentSession() = (auth.state.value as? AuthState.Authenticated)?.session?.sessionId

    override fun onStart() {
        super.onStart()
        access = lifecycleScope.launch {
            val staff = forum.staffMe().getOrNull()
            ensureActive()
            if (owner == null || owner != currentSession() || !staff.admitsLiveScan()) {
                finish()
                return@launch
            }
            admitted = true
            arSupport = ArCoreCapability.check(this@LiveScanActivity)
            binding.liveControls.isVisible = true
            startIfReady()
        }
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        startIfReady()
    }

    private fun hasCameraPermission() =
        ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private fun startIfReady() {
        if (!admitted || completed || pass != null || !resumed || isFinishing) return
        if (!hasCameraPermission()) {
            binding.liveHint.setText(R.string.camera_permission_needed)
            binding.liveAction.setText(R.string.grant_permission)
            return
        }
        clearReview()
        binding.liveInfo.isVisible = true
        binding.liveAction.isEnabled = false
        binding.liveHint.setText(R.string.live_scan_loading)
        binding.liveNote.setText(R.string.live_scan_local)
        binding.liveAction.setText(R.string.live_scan_stop)
        binding.liveDebug.text = null
        binding.liveProgress.isVisible = true
        binding.liveProgressLabel.isVisible = true
        binding.liveProgress.max = 100
        binding.liveProgress.progress = 0
        binding.liveProgressLabel.text = null
        binding.liveProgressLabel.contentDescription = null
        binding.liveTitle.setText(R.string.live_scan_open)
        lastFrame = null
        canCapture = false
        lastProgress = null
        pass = lifecycleScope.launch {
            val size = if (arMode) 640 else 320
            val verified = liveModels.sync(applicationContext, size).getOrDefault(false)
            ensureActive()
            if (verified) scans.syncAquaModel(applicationContext)
            camera.awaitCameraRelease()
            ensureActive()
            if (owner != currentSession()) {
                finish()
                return@launch
            }
            binding.liveHint.setText(R.string.live_scan_ready)
            binding.liveAction.isEnabled = true
            binding.liveOverlay.isVisible = true
            binding.livePreview.isVisible = !arMode
            if (arMode) {
                if (!verified) {
                    fallback()
                    return@launch
                }
                if (!startAr(size)) return@launch
            } else {
                camera.start(if (verified) size else null)
            }
            // The camera job stays owned by the activity until coverage or the
            // explicit Stop action ends it. There is no elapsed-time cutoff.
            awaitCancellation()
        }
    }

    private fun gapText(gap: CoverageGap?): String = when (gap) {
        is CoverageGap.Leaves -> getString(R.string.live_scan_gap_leaves, gap.pending)
        is CoverageGap.Sectors -> getString(R.string.live_scan_gap_sectors, gap.covered, gap.needed)
        CoverageGap.NoLeaves -> getString(R.string.live_scan_gap_none)
        null -> ""
    }

    private fun updateProgress(frame: LiveFrame, coverageFraction: Float?) {
        val sampling = frame.scanType == ScanType.SAMPLE
        val title = getString(if (sampling) R.string.live_scan_large else R.string.live_scan_by_leaf)
        if (binding.liveTitle.text != title) binding.liveTitle.text = title
        val fraction = frame.progressFraction(coverageFraction)
        binding.liveProgress.progress = (fraction * 100).toInt().coerceIn(0, 100)
        val label = buildString {
            if (frame.target > 0) {
                val format = if (sampling) R.string.live_scan_sample_progress else R.string.live_scan_leaf_progress
                append(getString(format, frame.finishedLeaves, frame.target))
            }
            if (frame.flagged > 0) {
                append('\n')
                append(getString(R.string.live_scan_flagged, frame.flagged))
            }
            if (frame.leaves.isNotEmpty() && canCapture) {
                append('\n')
                append(getString(if (frame.lockedId == null) R.string.live_scan_tap_leaf else R.string.live_scan_release_leaf))
            }
        }
        if (binding.liveProgressLabel.text != label) binding.liveProgressLabel.text = label
        // A second crop can need different advice. Keep it available on focus without
        // making the overlay a TalkBack target or interrupting the main live region.
        val extra = frame.leaves.firstOrNull {
            it.hint != null && it.hint != Hint.KEEP_GOING && it.hint != frame.hint
        }?.hint
        val description = extra?.let { "$label\n${hintText(it, frame.leaves.size)}" }
        if (binding.liveProgressLabel.contentDescription != description) {
            binding.liveProgressLabel.contentDescription = description
        }
    }

    private fun switchMode(ar: Boolean) {
        pass?.cancel()
        pass = null
        camera.stop()
        hidePreview()
        arMode = ar
        completed = false
        pendingInstall = false
        startIfReady()
    }

    private fun fallback() {
        Toast.makeText(this, R.string.live_scan_fallback, Toast.LENGTH_SHORT).show()
        switchMode(false)
    }

    private fun startAr(size: Int): Boolean {
        val session = ArCoreSessionController(this)
        val outcome = session.start(userRequestedInstall = !pendingInstall)
        pendingInstall = outcome == ArCoreStartResult.NEEDS_INSTALL
        if (pendingInstall) {
            // The AR services prompt has its own lifecycle. Retry once on return.
            pass = null
            binding.liveHint.setText(R.string.live_scan_ar_install)
            binding.liveAction.setText(R.string.live_scan_again)
            return false
        }
        if (outcome != ArCoreStartResult.STARTED) {
            session.close()
            fallback()
            return false
        }
        val view = binding.liveControls
        camera.startAr(size, session, view.width, view.height, view.display?.rotation ?: 0)
        return arMode
    }

    private fun renderAr(frame: LiveFrame?, bitmap: Bitmap, progress: ArProgress) {
        lastFrame = frame
        lastProgress = progress
        binding.liveOverlay.showLive(frame, bitmap, progress)
        if (frame != null) updateProgress(frame, progress.fraction)
        binding.liveAnchor.isVisible = progress.needsAnchor
        val label = when (progress.direction) {
            ArDirection.AIM -> R.string.live_scan_aim
            ArDirection.RETRY -> R.string.live_scan_retry
            ArDirection.TRACKING -> R.string.live_scan_tracking
            ArDirection.RANGE -> R.string.live_scan_range
            ArDirection.FIND -> R.string.live_scan_find
            ArDirection.LEFT -> R.string.live_scan_left
            ArDirection.RIGHT -> R.string.live_scan_right
            ArDirection.HIGHER -> R.string.live_scan_higher
            ArDirection.LOWER -> R.string.live_scan_lower
            ArDirection.COVERED -> R.string.live_scan_covered
        }
        val message = if (progress.needsAnchor) {
            getString(label)
        } else {
            getString(R.string.live_scan_progress, progress.covered.size, progress.total, getString(label))
        }
        binding.liveDirection.isVisible = true
        if (binding.liveDirection.text != message) binding.liveDirection.text = message
        if (LiveCoverage.complete(frame, progress, ar = true)) endPass(covered = true)
    }

    private fun hintText(value: Hint?, visible: Int): String {
        val hint = when (value) {
            Hint.MORE_LIGHT -> R.string.live_scan_dark
            Hint.REDUCE_GLARE -> R.string.live_scan_bright
            Hint.CLOSER -> R.string.live_scan_closer
            Hint.HOLD_STILL -> R.string.live_scan_still
            Hint.HOLD_LEAF -> R.string.live_scan_hold_leaf
            Hint.FIT_LEAF -> R.string.live_scan_fit_leaf
            Hint.SHOW_UNDERSIDE -> R.string.live_scan_under
            Hint.SHOW_OLDER_LEAVES -> R.string.live_scan_older
            Hint.SHOW_NEWEST_LEAVES -> R.string.live_scan_newest
            Hint.SHOW_UPPER -> R.string.live_scan_upper
            Hint.SHOW_MIDDLE -> R.string.live_scan_middle
            Hint.SHOW_LOWER -> R.string.live_scan_bottom
            Hint.SHOW_LEFT -> R.string.live_scan_show_left
            Hint.SHOW_RIGHT -> R.string.live_scan_show_right
            Hint.MOVE_AROUND -> R.string.live_scan_around
            Hint.SHOW_MORE -> R.string.live_scan_show_more
            Hint.KEEP_GOING -> R.string.live_scan_continue
            Hint.FIND_LEAVES -> R.string.live_scan_find_leaves
            else -> R.string.live_scan_ready
        }
        return getString(hint, visible)
    }

    private fun render(current: LiveScanController.Sample) {
        if (arMode && !current.metrics.inference) {
            fallback()
            return
        }
        val text = hintText(current.hint, current.visible)
        canCapture = current.judging
        val metrics = current.metrics
        if (binding.liveHint.text != text) binding.liveHint.text = text
        binding.liveNote.setText(
            when {
                !metrics.inference -> R.string.live_scan_unavailable
                !current.judging -> R.string.live_scan_finder
                else -> R.string.live_scan_local
            },
        )
        if (arSupport == ArCoreSupport.TRANSIENT) arSupport = ArCoreCapability.check(this)
        binding.liveMode.isVisible = arMode || (metrics.inference && arSupport in setOf(ArCoreSupport.SUPPORTED, ArCoreSupport.NEEDS_INSTALL))
        binding.liveMode.setText(if (arMode) R.string.live_scan_use_2d else R.string.live_scan_use_ar)
        val arStatus = when {
            arMode -> R.string.live_scan_ar_active
            arSupport == ArCoreSupport.SUPPORTED -> R.string.live_scan_ar_ready
            arSupport == ArCoreSupport.NEEDS_INSTALL -> R.string.live_scan_ar_install
            else -> R.string.live_scan_ar_2d
        }
        val stages = if (metrics.inference) {
            getString(
                R.string.live_scan_debug_models,
                metrics.inputSize,
                metrics.delegate,
                metrics.peakMemoryMb ?: 0,
                metrics.detectorMs ?: 0.0,
                metrics.aquaMs ?: 0.0,
            ) + "\n" + getString(
                R.string.live_scan_debug_tracks,
                metrics.totalTracks,
                metrics.newIdsPerFrame,
                metrics.viewsPerTrack.joinToString(" / "),
            ) + "\n" + getString(
                R.string.live_scan_debug_speed,
                metrics.detectorAccelerator ?: metrics.delegate,
                metrics.detectFrameMeanMs ?: metrics.detectorMs ?: 0.0,
                metrics.detectFrameP90Ms ?: metrics.detectorMs ?: 0.0,
                metrics.aquaInferenceMeanMs ?: metrics.aquaMs ?: 0.0,
                metrics.aquaInferenceP90Ms ?: metrics.aquaMs ?: 0.0,
            ) + "\n"
        } else {
            ""
        }
        binding.liveDebug.text = getString(
            R.string.live_scan_debug,
            metrics.fps,
            metrics.meanAnalysisMs,
            metrics.thermalStatus,
            current.visible,
        ) + "\n" + stages + getString(arStatus)
    }

    private fun hidePreview() {
        binding.liveMode.isVisible = false
        binding.liveDirection.isVisible = false
        binding.liveAnchor.isVisible = false
        binding.liveInfo.isVisible = false
        binding.liveOverlay.show(emptyList())
        binding.liveOverlay.isVisible = false
        binding.livePreview.isVisible = false
        binding.liveProgress.isVisible = false
        binding.liveProgressLabel.isVisible = false
        binding.liveDebug.isVisible = false
    }

    /**
     * [covered] is true only when the pass reached full coverage ([LiveCoverage]).
     * Such a pass is sent by itself. An explicit Stop before coverage sends
     * nothing and costs nothing.
     */
    private fun endPass(error: Int? = null, covered: Boolean = false) {
        val gap = LiveCoverage.gap(lastFrame, lastProgress, arMode)
        pass?.cancel()
        pass = null
        completed = true
        hidePreview()
        arMode = false
        binding.liveAction.setText(R.string.live_scan_again)
        binding.liveHint.setText(error ?: R.string.live_scan_done)
        if (error != null) {
            camera.stop()
            return
        }
        binding.liveAction.isEnabled = false
        camera.stop { result ->
            binding.liveAction.isEnabled = true
            if (!completed || isFinishing || owner != currentSession()) {
                result?.clear()
                return@stop
            }
            if (result == null) {
                binding.liveHint.setText(R.string.live_scan_empty)
                return@stop
            }
            if (covered) {
                val session = owner
                if (session == null || !admitted) {
                    result.clear()
                    return@stop
                }
                result.markCovered()
                LiveSessionHolder.publish(result, session)
                runCatching { startActivity(LiveResultActivity.intent(this, result.passId)) }
                    .onFailure {
                        LiveSessionHolder.find(result.passId)?.let(LiveSessionHolder::close)
                        binding.liveHint.setText(R.string.live_scan_failed)
                        return@stop
                    }
                finish()
            } else {
                report = result.report
                binding.liveShare.isVisible = true
                // Keep the image-free report for sharing; the frames are dropped unsent.
                result.clear()
                binding.liveHint.setText(R.string.live_scan_incomplete)
                binding.liveNote.text = if (result.report.inference) {
                    gapText(gap)
                } else {
                    getString(R.string.live_scan_unavailable)
                }
            }
        }
    }

    private fun clearReview() {
        report = null
        binding.liveShare.isVisible = false
    }

    override fun onPause() {
        resumed = false
        if (pass != null) endPass(R.string.live_scan_interrupted)
        super.onPause()
    }

    override fun onStop() {
        access?.cancel()
        admitted = false
        binding.liveControls.isVisible = false
        super.onStop()
    }

    override fun onDestroy() {
        clearReview()
        camera.release()
        super.onDestroy()
    }
}
