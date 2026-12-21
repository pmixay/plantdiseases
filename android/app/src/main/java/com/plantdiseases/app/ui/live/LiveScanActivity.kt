package com.plantdiseases.app.ui.live

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Bundle
import android.widget.ScrollView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import android.view.Gravity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.OnBackPressedCallback
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.isVisible
import androidx.lifecycle.lifecycleScope
import com.google.android.material.card.MaterialCardView
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.GuideDataProvider
import com.plantdiseases.app.data.model.SpeciesCandidate
import com.plantdiseases.app.data.repository.ForumRepository
import com.plantdiseases.app.data.repository.LiveModelRepository
import com.plantdiseases.app.data.repository.LiveScanRepository
import com.plantdiseases.app.data.repository.ScanRepository
import com.plantdiseases.app.databinding.ActivityLiveScanBinding
import com.plantdiseases.app.ui.common.MeteredAccessUi
import com.plantdiseases.app.ui.common.SpeciesInfoCardView
import com.plantdiseases.app.ui.guide.GuideDetailActivity
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.live.ArCoreCapability
import com.plantdiseases.app.util.live.ArCoreSessionController
import com.plantdiseases.app.util.live.ArCoreStartResult
import com.plantdiseases.app.util.live.ArCoreSupport
import com.plantdiseases.app.util.live.ArDirection
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.CoverageGap
import com.plantdiseases.app.util.live.ScanType
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LeafSensitivity
import com.plantdiseases.app.util.live.LeafState
import com.plantdiseases.app.util.live.LiveCoverage
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.LiveReview
import com.plantdiseases.app.util.live.LiveSessionReport
import com.plantdiseases.app.util.live.VisibleLeaf
import com.plantdiseases.app.util.live.CaptureCheckStatus
import com.plantdiseases.app.util.live.captureChecks
import com.plantdiseases.app.util.live.captureProgress
import dagger.hilt.android.AndroidEntryPoint
import java.io.File
import javax.inject.Inject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@AndroidEntryPoint
class LiveScanActivity : AppCompatActivity() {
    @Inject lateinit var forum: ForumRepository

    @Inject lateinit var liveModels: LiveModelRepository

    @Inject lateinit var liveScans: LiveScanRepository

    @Inject lateinit var scans: ScanRepository

    @Inject lateinit var auth: AuthRepository

    private lateinit var binding: ActivityLiveScanBinding
    private lateinit var camera: LiveScanController
    private var access: Job? = null
    private var pass: Job? = null
    private var confirmation: Job? = null
    private var display: Job? = null
    private var review: LiveReview? = null
    private var reviewIndex = 0
    private var checkFailed = false
    private var owner: String? = null
    private var resumed = false
    private var admitted = false
    private var completed = false
    private var arMode = false
    private var pendingInstall = false
    private var arSupport = ArCoreSupport.TRANSIENT
    private var lastFrame: LiveFrame? = null
    private var lastProgress: ArProgress? = null
    private var speciesDialog: AlertDialog? = null
    private var species: SpeciesCandidate? = null
    private var sensitivity: Job? = null
    private var showingMap = false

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
        binding.liveCameraSpace.addOnLayoutChangeListener { view, _, _, _, _, _, _, _, _ ->
            binding.liveOverlay.setCameraSpace(view.top, view.bottom)
        }
        binding.liveOverlay.addOnLayoutChangeListener { view, _, _, _, _, _, _, _, _ ->
            camera.resizeAr(view.width, view.height, view.display?.rotation ?: 0)
        }
        binding.liveMode.setOnClickListener { switchMode(!arMode) }
        binding.liveAnchor.setOnClickListener { camera.requestAnchor() }
        binding.liveSpecies.setOnClickListener { showPlant() }
        binding.liveExplain.setOnClickListener { toggleExplanation() }
        binding.liveResultsExplain.setOnClickListener { toggleExplanation() }
        binding.liveClose.setOnClickListener { requestClose() }
        binding.liveResultsClose.setOnClickListener { requestClose() }
        binding.liveResultsNewScan.setOnClickListener { startNewScan() }
        binding.liveResultsShare.setOnClickListener { review?.let { shareReport(it.report) } }
        binding.liveInfo.setOnClickListener { binding.liveDebug.isVisible = !binding.liveDebug.isVisible }
        binding.liveShare.setOnClickListener { review?.let { shareReport(it.report) } }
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
        onBackPressedDispatcher.addCallback(
            this,
            object : OnBackPressedCallback(true) {
                override fun handleOnBackPressed() = requestClose()
            },
        )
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
            binding.liveControls.isVisible = review == null
            binding.liveResults.isVisible = review != null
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

    private fun showResults(result: LiveReview) {
        binding.liveControls.isVisible = false
        binding.liveResults.isVisible = true
        binding.liveResultVerdict.text = getString(R.string.live_scan_result_verdict)
        binding.liveResultSummary.text = reviewSummary(result)
        renderReviewQueue(result)
    }

    private fun setReviewStatus(@androidx.annotation.StringRes resource: Int) {
        binding.liveResultCheck.setText(resource)
        binding.liveNote.setText(resource)
    }

    private fun renderReviewQueue(result: LiveReview) {
        val ids = result.frames.map { it.id }
        val completed = result.frames.filter { result.answer(it.id) != null }.map { it.id }.toSet()
        val checks = captureChecks(ids, result.requested, result.awaiting, checkFailed, completed)
        binding.liveResultProgress.progress = captureProgress(checks)
        binding.liveResultProgress.isVisible = checks.isNotEmpty()
        binding.liveResultCheck.text = when {
            checks.isEmpty() -> getString(R.string.live_scan_no_captures)
            checkFailed -> getString(R.string.live_scan_check_failed)
            result.awaiting -> getString(R.string.live_scan_checking, checks.size)
            result.requested -> getString(R.string.live_scan_check_done, checks.size)
            else -> getString(R.string.live_scan_check_queued, checks.size)
        }
        clearQueue()
        checks.forEachIndexed { index, check ->
            val frame = result.frames[index]
            val row = MaterialCardView(this).apply {
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ).also { it.bottomMargin = resources.getDimensionPixelSize(R.dimen.space_sm) }
                radius = resources.getDimension(R.dimen.radius_md)
                setCardBackgroundColor(getColor(R.color.surface))
                isClickable = true
                setOnClickListener {
                    reviewIndex = index
                    showFrame(result)
                }
            }
            val content = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(
                    resources.getDimensionPixelSize(R.dimen.space_sm),
                    resources.getDimensionPixelSize(R.dimen.space_sm),
                    resources.getDimensionPixelSize(R.dimen.space_sm),
                    resources.getDimensionPixelSize(R.dimen.space_sm),
                )
            }
            val thumbnail = LiveOverlayView(this).apply {
                layoutParams = LinearLayout.LayoutParams(80.dp(), 80.dp())
                val bytes = frame.jpeg
                val image = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                if (image != null) show(listOf(VisibleLeaf(frame.id, frame.box, LeafState.UNSURE)), image)
                contentDescription = getString(R.string.live_scan_capture_thumbnail, index + 1)
            }
            val text = TextView(this).apply {
                layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
                    .also { it.marginStart = resources.getDimensionPixelSize(R.dimen.space_sm) }
                setTextColor(getColor(R.color.on_surface))
                textSize = resources.getDimension(R.dimen.text_body) / resources.displayMetrics.scaledDensity
                text = getString(
                    when (check.status) {
                        CaptureCheckStatus.QUEUED -> R.string.live_capture_queued
                        CaptureCheckStatus.CHECKING -> R.string.live_capture_checking
                        CaptureCheckStatus.DONE -> R.string.live_capture_done
                        CaptureCheckStatus.FAILED -> R.string.live_capture_failed
                    },
                    index + 1,
                    frameState(result, frame.id),
                )
            }
            content.addView(thumbnail)
            content.addView(text)
            row.addView(content)
            binding.liveQueue.addView(row)
        }
    }

    private fun frameState(result: LiveReview, id: Int): String {
        val answer = result.answer(id) ?: return getString(R.string.live_scan_unsure)
        return if (answer.isHealthy) getString(R.string.status_healthy) else getString(R.string.status_disease)
    }

    private fun clearQueue() {
        binding.liveQueue.removeAllViews()
    }

    private fun startNewScan() {
        if (confirmation?.isActive == true) {
            requestClose()
            return
        }
        clearReview()
        binding.liveControls.isVisible = true
        completed = false
        startIfReady()
    }

    private fun requestClose() {
        if (confirmation?.isActive == true) {
            AlertDialog.Builder(this)
                .setTitle(R.string.live_scan_check_in_progress_title)
                .setMessage(R.string.live_scan_check_in_progress_body)
                .setNegativeButton(R.string.live_scan_keep_checking, null)
                .setPositiveButton(R.string.live_scan_close_anyway) { _, _ ->
                    confirmation?.cancel()
                    finish()
                }
                .show()
            return
        }
        finish()
    }

    private fun Int.dp(): Int = (this * resources.displayMetrics.density).toInt()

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
            review = result
            if (covered) {
                result.markCovered()
                showResults(result)
                send(result)
            } else {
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

    /**
     * Send a fully covered pass: the selected leaf frames first, then the wide
     * frame for the plant's name. Both carry the pass id, so they are one charge.
     */
    private fun send(result: LiveReview) {
        val session = owner ?: return
        if (!admitted || session != currentSession()) return
        val batch = result.begin()
        val plant = result.takePlant()
        showResults(result)
        if (batch.isEmpty() && plant == null) {
            setReviewStatus(R.string.live_scan_no_selection)
            return
        }
        setReviewStatus(R.string.live_scan_sending)
        if (batch.isNotEmpty()) showFrame(result)
        if (plant != null) {
            binding.liveTitle.isVisible = false
            binding.liveSpecies.isVisible = true
            binding.liveSpecies.isEnabled = false
            binding.liveSpecies.setText(R.string.live_scan_plant_wait)
        }
        confirmation = lifecycleScope.launch {
            var denied: Throwable? = null
            if (batch.isNotEmpty()) {
                val response = liveScans.confirm(batch.map { it.jpeg }, result.passId, session)
                if (review !== result || session != currentSession()) return@launch
                denied = response.exceptionOrNull()?.takeIf(MeteredAccessUi::handles)
                checkFailed = !result.merge(response.getOrNull())
                showFrame(result)
            }
            // An exhausted allowance would refuse the identification as well.
            if (plant != null && denied == null) {
                val locale = LocaleHelper.getSavedLanguage(this@LiveScanActivity)
                val response = liveScans.identifyWholePlant(plant, result.passId, locale, session)
                if (review !== result || session != currentSession()) return@launch
                denied = response.exceptionOrNull()?.takeIf(MeteredAccessUi::handles)
                species = response.getOrNull()?.takeIf { it.available }?.results
                    ?.filter { !it.scientificName.isNullOrBlank() && it.score in 0f..1f && it.score > 0f }
                    ?.maxByOrNull { it.score }
            }
            if (plant != null) {
                binding.liveSpecies.isEnabled = species != null
                binding.liveSpecies.text = species?.scientificName ?: getString(R.string.live_scan_plant_failed)
                binding.liveResultVerdict.text = species?.scientificName
                    ?: getString(R.string.live_scan_result_verdict)
            }
            renderReviewQueue(result)
            if (batch.isEmpty() && denied == null) {
                setReviewStatus(
                    if (species != null) R.string.live_scan_sent_plant else R.string.live_scan_no_selection,
                )
            }
            denied?.let { limit ->
                binding.liveResultCheck.text = MeteredAccessUi.body(this@LiveScanActivity, limit)
                if (resumed) MeteredAccessUi.showDialog(this@LiveScanActivity, limit)
            }
        }
    }

    private fun showFrame(result: LiveReview) {
        resetExplanation()
        if (result.frames.isEmpty()) {
            renderReviewQueue(result)
            return
        }
        val frame = result.frames[reviewIndex]
        val answer = result.answer(frame.id)
        val state = when {
            answer == null -> LeafState.UNSURE
            answer.isHealthy -> LeafState.HEALTHY
            else -> LeafState.DISEASED
        }
        val description = when {
            answer != null -> if (LocaleHelper.isRussian(this)) answer.diseaseNameRu.ifBlank { answer.diseaseName } else answer.diseaseName
            !result.awaiting -> getString(R.string.live_scan_unconfirmed)
            frame.audit -> getString(R.string.live_scan_audit)
            else -> getString(R.string.live_scan_unsure)
        }
        binding.liveHint.text = getString(R.string.live_scan_leaf, reviewIndex + 1, description)
        binding.liveNote.text = when {
            checkFailed -> getString(R.string.live_scan_failed)
            result.awaiting -> getString(R.string.live_scan_sending)
            else -> reviewSummary(result)
        }
        binding.liveResultVerdict.text = getString(R.string.live_scan_result_verdict)
        binding.liveResultSummary.text = reviewSummary(result)
        renderReviewQueue(result)
        val article = answer?.classKey?.let(GuideDataProvider::guideIdForDisease)
        binding.liveGuide.isVisible = article != null
        binding.liveReview.isVisible = false
        binding.liveReview.show(emptyList())
        binding.liveReview.contentDescription = binding.liveHint.text
        binding.liveReview.setOnClickListener(null)
        binding.liveReview.isClickable = false
        if (article != null) {
            val open = android.view.View.OnClickListener { GuideDetailActivity.start(this, article) }
            binding.liveGuide.setOnClickListener(open)
            binding.liveReview.setOnClickListener(open)
        }
        display?.cancel()
        display = lifecycleScope.launch {
            val image = withContext(Dispatchers.Default) {
                val bytes = frame.jpeg
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            } ?: return@launch
            if (review !== result) return@launch
            binding.liveReview.show(listOf(VisibleLeaf(frame.id, frame.box, state)), image)
            binding.liveReview.isVisible = true
            binding.liveExplain.isVisible = state == LeafState.DISEASED
            binding.liveResultsExplain.isVisible = state == LeafState.DISEASED
        }
    }

    /** The species card for the plant the pass identified. */
    private fun showPlant() {
        val match = species ?: return
        if (review == null || !admitted || !resumed || owner != currentSession()) return
        val card = SpeciesInfoCardView(this)
        card.bind(lifecycleScope, match.scientificName, match.displayCommonName)
        speciesDialog = AlertDialog.Builder(this)
            .setTitle(R.string.live_scan_plant_match)
            .setView(ScrollView(this).apply { addView(card) })
            .setPositiveButton(android.R.string.ok, null)
            .show()
    }

    private fun reviewSummary(result: LiveReview): String {
        val accepted = result.frames.count { result.answer(it.id) != null }
        val summary = getString(R.string.live_scan_summary, accepted, result.frames.size - accepted)
        val target = result.report.sampleTarget ?: return summary
        return getString(R.string.live_scan_sample_progress, target, target) + "\n" + summary
    }

    private fun resetExplanation() {
        sensitivity?.cancel()
        sensitivity = null
        showingMap = false
        binding.liveExplain.isVisible = false
        binding.liveResultsExplain.isVisible = false
        binding.liveExplain.isEnabled = true
        binding.liveResultsExplain.isEnabled = true
        binding.liveExplain.setText(R.string.live_scan_explain)
        binding.liveResultsExplain.setText(R.string.live_scan_explain)
        binding.liveResultsNote.text = null
        binding.liveReview.highlight(emptyList())
    }

    private fun toggleExplanation() {
        val result = review ?: return
        val frame = result.frames.getOrNull(reviewIndex) ?: return
        val answer = result.answer(frame.id)?.takeUnless { it.isHealthy } ?: return
        if (showingMap) {
            resetExplanation()
            binding.liveExplain.isVisible = true
            binding.liveResultsExplain.isVisible = true
            binding.liveNote.text = reviewSummary(result)
            return
        }
        binding.liveNote.setText(R.string.live_scan_explaining)
        binding.liveResultsNote.setText(R.string.live_scan_explaining)
        binding.liveExplain.isEnabled = false
        binding.liveResultsExplain.isEnabled = false
        sensitivity = lifecycleScope.launch {
            val cells = withContext(Dispatchers.Default) {
                val bytes = frame.jpeg
                val image = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return@withContext emptyList()
                try {
                    LeafSensitivity.analyze(applicationContext, image, frame.box, answer) { isActive }
                } finally {
                    image.recycle()
                }
            }
            if (review !== result || result.frames.getOrNull(reviewIndex) !== frame) return@launch
            if (cells.isEmpty()) {
                binding.liveExplain.isVisible = false
                binding.liveResultsExplain.isVisible = false
                binding.liveNote.setText(R.string.live_scan_no_map)
                binding.liveResultsNote.setText(R.string.live_scan_no_map)
            } else {
                showingMap = true
                binding.liveReview.highlight(cells)
                binding.liveNote.setText(R.string.live_scan_map_note)
                binding.liveResultsNote.setText(R.string.live_scan_map_note)
                binding.liveExplain.setText(R.string.live_scan_hide_map)
                binding.liveResultsExplain.setText(R.string.live_scan_hide_map)
                binding.liveExplain.isEnabled = true
                binding.liveResultsExplain.isEnabled = true
            }
        }
    }

    private fun clearReview() {
        speciesDialog?.dismiss()
        speciesDialog = null
        species = null
        binding.liveTitle.isVisible = true
        binding.liveSpecies.isVisible = false
        binding.liveSpecies.isEnabled = false
        binding.liveSpecies.setText(R.string.live_scan_plant_wait)
        resetExplanation()
        display?.cancel()
        confirmation?.cancel()
        review?.clear()
        review = null
        reviewIndex = 0
        checkFailed = false
        binding.liveReview.show(emptyList())
        binding.liveReview.isVisible = false
        binding.liveShare.isVisible = false
        binding.liveGuide.isVisible = false
        binding.liveResults.isVisible = false
        clearQueue()
    }

    private fun shareReport(result: LiveSessionReport) {
        lifecycleScope.launch {
            val uri = withContext(Dispatchers.IO) {
                runCatching {
                    val directory = File(cacheDir, "live-reports").apply { mkdirs() }
                    val cutoff = System.currentTimeMillis() - 86_400_000L
                    directory.listFiles()?.filter { it.lastModified() < cutoff }?.forEach { it.delete() }
                    val file = File.createTempFile("live-", ".json", directory)
                    file.writeText(result.toJson())
                    FileProvider.getUriForFile(this@LiveScanActivity, "$packageName.fileprovider", file)
                }.getOrNull()
            }
            if (!resumed || !admitted || owner != currentSession() || review?.report !== result) return@launch
            if (uri == null) {
                Toast.makeText(this@LiveScanActivity, R.string.live_scan_share_error, Toast.LENGTH_SHORT).show()
                return@launch
            }
            val share = Intent(Intent.ACTION_SEND).apply {
                type = "application/json"
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(share, getString(R.string.live_scan_share)))
        }
    }

    override fun onPause() {
        resumed = false
        if (pass != null) endPass(R.string.live_scan_interrupted)
        super.onPause()
    }

    override fun onStop() {
        speciesDialog?.dismiss()
        speciesDialog = null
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
