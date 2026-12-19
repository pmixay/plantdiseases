package com.plantdiseases.app.ui.live

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Bundle
import android.os.SystemClock
import android.widget.ImageView
import android.widget.ScrollView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.isVisible
import androidx.lifecycle.lifecycleScope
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
import com.plantdiseases.app.ui.common.SpeciesInfoCardView
import com.plantdiseases.app.ui.guide.GuideDetailActivity
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.live.ArCoreCapability
import com.plantdiseases.app.util.live.ArCoreSessionController
import com.plantdiseases.app.util.live.ArCoreStartResult
import com.plantdiseases.app.util.live.ArCoreSupport
import com.plantdiseases.app.util.live.ArDirection
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.Guidance
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LeafSensitivity
import com.plantdiseases.app.util.live.LeafState
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.LiveReview
import com.plantdiseases.app.util.live.LiveSessionReport
import com.plantdiseases.app.util.live.VisibleLeaf
import dagger.hilt.android.AndroidEntryPoint
import java.io.File
import javax.inject.Inject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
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
    private var identification: Job? = null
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
                binding.liveOverlay.show(frame.leaves)
                if (frame.ready) endPass()
            },
            onSample = ::render,
            onError = { if (arMode) fallback() else endPass(R.string.camera_error) },
        )
        binding.liveOverlay.addOnLayoutChangeListener { view, _, _, _, _, _, _, _, _ ->
            camera.resizeAr(view.width, view.height, view.display?.rotation ?: 0)
        }
        binding.liveMode.setOnClickListener { switchMode(!arMode) }
        binding.liveAnchor.setOnClickListener { camera.requestAnchor() }
        binding.liveSpecies.setOnClickListener { showPlant() }
        binding.liveExplain.setOnClickListener { toggleExplanation() }
        binding.liveClose.setOnClickListener { finish() }
        binding.liveInfo.setOnClickListener { binding.liveDebug.isVisible = !binding.liveDebug.isVisible }
        binding.liveShare.setOnClickListener { review?.let { shareReport(it.report) } }
        binding.liveConfirm.setOnClickListener { confirm() }
        binding.liveNext.setOnClickListener {
            val result = review ?: return@setOnClickListener
            if (result.frames.size < 2) return@setOnClickListener
            reviewIndex = (reviewIndex + 1) % result.frames.size
            showFrame(result)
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
        binding.liveAction.isEnabled = true
        binding.liveHint.setText(R.string.live_scan_loading)
        binding.liveNote.setText(R.string.live_scan_local)
        binding.liveAction.setText(R.string.live_scan_stop)
        binding.liveDebug.text = null
        binding.liveProgress.isVisible = true
        binding.liveProgress.progress = 0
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
            val started = SystemClock.elapsedRealtime()
            while (true) {
                val elapsed = SystemClock.elapsedRealtime() - started
                binding.liveProgress.progress = elapsed.toInt().coerceAtMost(binding.liveProgress.max)
                if (elapsed >= Guidance.SCAN_LIMIT_MS) break
                delay(200)
            }
            endPass()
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
        binding.liveOverlay.show(frame?.leaves.orEmpty(), bitmap, progress)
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
        if (frame?.ready == true && progress.sufficient) endPass()
    }

    private fun render(current: LiveScanController.Sample) {
        if (arMode && !current.metrics.inference) {
            fallback()
            return
        }
        val hint = when (current.hint) {
            Hint.MORE_LIGHT -> R.string.live_scan_dark
            Hint.REDUCE_GLARE -> R.string.live_scan_bright
            Hint.CLOSER -> R.string.live_scan_closer
            Hint.HOLD_STILL -> R.string.live_scan_still
            Hint.SHOW_UNDERSIDE -> R.string.live_scan_under
            Hint.SHOW_OLDER_LEAVES -> R.string.live_scan_older
            Hint.SHOW_NEWEST_LEAVES -> R.string.live_scan_newest
            Hint.KEEP_GOING -> R.string.live_scan_continue
            else -> R.string.live_scan_ready
        }
        val text = getString(hint, current.visible)
        if (binding.liveHint.text != text) binding.liveHint.text = text
        val metrics = current.metrics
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
        binding.liveDebug.isVisible = false
    }

    private fun endPass(error: Int? = null) {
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
            binding.liveTitle.isVisible = !result.hasOverview
            binding.liveSpecies.isVisible = result.hasOverview
            binding.liveShare.isVisible = true
            if (result.frames.isNotEmpty()) {
                showFrame(result)
            } else {
                binding.liveNote.setText(
                    if (result.report.inference) R.string.live_scan_no_selection else R.string.live_scan_unavailable,
                )
            }
        }
    }

    private fun showFrame(result: LiveReview) {
        resetExplanation()
        val frame = result.frames[reviewIndex]
        val answer = result.answer(frame.id)
        val state = when {
            answer == null -> LeafState.UNSURE
            answer.isHealthy -> LeafState.HEALTHY
            else -> LeafState.DISEASED
        }
        val description = when {
            answer != null -> if (LocaleHelper.isRussian(this)) answer.diseaseNameRu.ifBlank { answer.diseaseName } else answer.diseaseName
            result.requested -> getString(R.string.live_scan_unconfirmed)
            frame.audit -> getString(R.string.live_scan_audit)
            else -> getString(R.string.live_scan_unsure)
        }
        binding.liveHint.text = getString(R.string.live_scan_leaf, frame.id, description)
        binding.liveNote.text = when {
            checkFailed -> getString(R.string.live_scan_failed)
            result.requested -> reviewSummary(result)
            else -> getString(R.string.live_scan_consent, result.frames.size)
        }
        binding.liveConfirm.isVisible = !result.requested
        binding.liveConfirm.isEnabled = false
        binding.liveNext.isVisible = result.frames.size > 1
        binding.liveNext.text = getString(R.string.live_scan_next, reviewIndex + 1, result.frames.size)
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
            binding.liveConfirm.isEnabled = !result.requested
            binding.liveExplain.isVisible = state == LeafState.DISEASED
        }
    }

    /** The optional species request uses its own preview, consent and allowance. */
    private fun showPlant() {
        val result = review ?: return
        val session = owner ?: return
        if (!admitted || !resumed || session != currentSession()) return
        val match = species
        if (match != null) {
            val card = SpeciesInfoCardView(this)
            card.bind(lifecycleScope, match.scientificName, match.displayCommonName)
            speciesDialog = AlertDialog.Builder(this)
                .setTitle(R.string.live_scan_plant_match)
                .setView(ScrollView(this).apply { addView(card) })
                .setPositiveButton(android.R.string.ok, null)
                .show()
            return
        }
        val bytes = result.previewPlant() ?: return
        binding.liveSpecies.isEnabled = false
        identification = lifecycleScope.launch {
            val picture = withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size) }
            binding.liveSpecies.isEnabled = true
            if (picture == null || !resumed || review !== result || session != currentSession()) return@launch
            val preview = ImageView(this@LiveScanActivity).apply {
                adjustViewBounds = true
                maxHeight = resources.displayMetrics.heightPixels / 3
                scaleType = ImageView.ScaleType.FIT_CENTER
                setImageBitmap(picture)
            }
            speciesDialog = AlertDialog.Builder(this@LiveScanActivity)
                .setMessage(R.string.live_scan_plant_consent)
                .setView(preview)
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.live_scan_plant_send) { _, _ -> identifyPlant(result, session, bytes) }
                .show()
        }
    }

    private fun identifyPlant(result: LiveReview, session: String, preview: ByteArray) {
        if (!admitted || !resumed || review !== result || session != currentSession()) return
        val photo = result.takePlant(preview) ?: return
        binding.liveSpecies.isEnabled = false
        binding.liveSpecies.setText(R.string.live_scan_plant_wait)
        identification = lifecycleScope.launch {
            val response = liveScans.identifyWholePlant(photo, LocaleHelper.getSavedLanguage(this@LiveScanActivity), session)
            if (review !== result || session != currentSession()) return@launch
            val match = response.getOrNull()?.takeIf { it.available }?.results
                ?.filter { !it.scientificName.isNullOrBlank() && it.score in 0f..1f && it.score > 0f }
                ?.maxByOrNull { it.score }
            species = match
            binding.liveSpecies.isEnabled = match != null
            binding.liveSpecies.text = match?.scientificName ?: getString(R.string.live_scan_plant_failed)
            if (match != null && resumed && admitted) showPlant()
        }
    }

    private fun reviewSummary(result: LiveReview): String {
        val accepted = result.frames.count { result.answer(it.id) != null }
        return getString(R.string.live_scan_summary, result.report.totalTracks, accepted, result.frames.size - accepted)
    }

    private fun resetExplanation() {
        sensitivity?.cancel()
        sensitivity = null
        showingMap = false
        binding.liveExplain.isVisible = false
        binding.liveExplain.isEnabled = true
        binding.liveExplain.setText(R.string.live_scan_explain)
        binding.liveReview.highlight(emptyList())
    }

    private fun toggleExplanation() {
        val result = review ?: return
        val frame = result.frames.getOrNull(reviewIndex) ?: return
        val answer = result.answer(frame.id)?.takeUnless { it.isHealthy } ?: return
        if (showingMap) {
            resetExplanation()
            binding.liveExplain.isVisible = true
            binding.liveNote.text = reviewSummary(result)
            return
        }
        binding.liveNote.setText(R.string.live_scan_explaining)
        binding.liveExplain.isEnabled = false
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
                binding.liveNote.setText(R.string.live_scan_no_map)
            } else {
                showingMap = true
                binding.liveReview.highlight(cells)
                binding.liveNote.setText(R.string.live_scan_map_note)
                binding.liveExplain.setText(R.string.live_scan_hide_map)
                binding.liveExplain.isEnabled = true
            }
        }
    }

    private fun confirm() {
        val result = review ?: return
        val session = owner ?: return
        if (!admitted || !resumed || session != currentSession()) return
        val batch = result.begin()
        if (batch.isEmpty()) return
        binding.liveConfirm.isVisible = false
        binding.liveNext.isVisible = false
        binding.liveShare.isVisible = false
        binding.liveNote.setText(R.string.live_scan_sending)
        confirmation = lifecycleScope.launch {
            val response = withContext(Dispatchers.IO) {
                liveScans.confirm(batch.map { it.jpeg }, session)
            }
            if (review !== result || session != currentSession()) return@launch
            checkFailed = !result.merge(response.getOrNull())
            binding.liveShare.isVisible = true
            showFrame(result)
        }
    }

    private fun clearReview() {
        identification?.cancel()
        speciesDialog?.dismiss()
        speciesDialog = null
        species = null
        binding.liveTitle.isVisible = true
        binding.liveSpecies.isVisible = false
        binding.liveSpecies.isEnabled = true
        binding.liveSpecies.setText(R.string.live_scan_species)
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
        binding.liveConfirm.isVisible = false
        binding.liveGuide.isVisible = false
        binding.liveNext.isVisible = false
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
