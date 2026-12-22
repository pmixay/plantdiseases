package com.plantdiseases.app.ui.live

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.View
import android.widget.LinearLayout
import android.widget.Toast
import androidx.activity.OnBackPressedCallback
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.isVisible
import androidx.core.view.updatePadding
import androidx.core.widget.NestedScrollView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.data.GuideDataProvider
import com.plantdiseases.app.data.local.LiveScanEntity
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.repository.LiveScanRepository
import com.plantdiseases.app.data.repository.LiveScanStore
import com.plantdiseases.app.databinding.ActivityLiveResultBinding
import com.plantdiseases.app.databinding.LiveResultPageBinding
import com.plantdiseases.app.databinding.LiveResultRowBinding
import com.plantdiseases.app.ui.common.MeteredAccessUi
import com.plantdiseases.app.ui.garden.PhotoViewerActivity
import com.plantdiseases.app.ui.result.DiseaseAppearanceDialog
import com.plantdiseases.app.ui.result.slideCardsIn
import com.plantdiseases.app.ui.symptom.SymptomCheckerActivity
import com.plantdiseases.app.util.Haptics
import com.plantdiseases.app.util.ImageUtils
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.live.LiveResultData
import com.plantdiseases.app.util.live.LiveResultSession
import com.plantdiseases.app.util.live.LiveSessionHolder
import com.plantdiseases.app.util.live.LiveSpecies
import com.plantdiseases.app.util.live.ReviewStage
import com.plantdiseases.app.util.live.SaveState
import com.plantdiseases.app.util.live.asLivePhoto
import com.plantdiseases.app.util.live.box
import com.plantdiseases.app.util.live.species
import com.plantdiseases.app.util.live.toResultData
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The result of one live scan: the page of a photo scan, for several leaves.
 *
 * It opens on the pass in [LiveSessionHolder] while that lives, and otherwise on
 * the saved scan with the same pass id: from the gallery, or after process
 * death. A saved scan needs no account, sends no photos and costs nothing.
 */
@AndroidEntryPoint
class LiveResultActivity : AppCompatActivity() {
    @Inject lateinit var liveScans: LiveScanRepository

    @Inject lateinit var store: LiveScanStore

    @Inject lateinit var auth: AuthRepository

    private lateinit var binding: ActivityLiveResultBinding
    private lateinit var images: LiveResultImages
    private val content by lazy { LiveResultContent(this) }
    private var session: LiveResultSession? = null
    private var passId = ""

    /** Set once leaf answers can be shown. */
    private var data: LiveResultData? = null
    private var species: LiveSpecies? = null
    private var selected = -1
    private var savedAt: Long? = null
    private var bottomInset = 0
    private var watchedCheck = false
    private var dialog: AlertDialog? = null
    private var limit: AlertDialog? = null
    private var closing = false

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        passId = intent.getStringExtra(PASS_ID).orEmpty()
        val live = LiveSessionHolder.find(passId)
        session = live
        if (live != null && !ownsSession(live)) {
            close(false)
            return
        }
        // A pass still being checked may never be saved, so its frames stay out of the
        // system's recent-apps snapshot. Screenshots stay allowed.
        if (live != null && Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false)
        binding = ActivityLiveResultBinding.inflate(layoutInflater)
        setContentView(binding.root)
        applyInsets()
        images = LiveResultImages(this, binding.plantPage, binding.leafPage)
        selected = savedInstanceState?.getInt(LEAF_INDEX, -1) ?: -1
        bindActions()
        if (live != null) follow(live) else openSaved()
    }

    private fun applyInsets() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        ViewCompat.setOnApplyWindowInsetsListener(binding.root) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            bottomInset = bars.bottom
            view.setPadding(bars.left, bars.top, bars.right, 0)
            placeBottomInset()
            insets
        }
    }

    /** The bar's surface runs behind the navigation bar. Without the bar the page stops above it. */
    private fun placeBottomInset() {
        val bar = binding.bottomBar.isVisible
        binding.bottomBar.setContentPadding(0, 0, 0, bottomInset)
        binding.root.updatePadding(bottom = if (bar) 0 else bottomInset)
    }

    private fun follow(live: LiveResultSession) {
        live.overview?.let { wide -> images.overview({ wide }, live.review.report.inputSize) }
        lifecycleScope.launch {
            auth.state.collect { if (!ownsSession(live)) close(false) }
        }
        lifecycleScope.launch {
            live.stage.collect { stage ->
                if (!closing && !isFinishing) {
                    if (stage == ReviewStage.CLOSED) finish() else render(live, stage)
                }
            }
        }
        lifecycleScope.launch {
            live.saved.collect { if (!closing) showSaveState(live, it) }
        }
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                live.stage.collect { if (it == ReviewStage.DONE) showLimit() }
            }
        }
        live.start(liveScans, store, LocaleHelper.getSavedLanguage(this))
    }

    private fun openSaved() {
        binding.plantPage.status.root.isVisible = false
        binding.plantPage.skeleton.isVisible = true
        lifecycleScope.launch {
            val saved = store.find(passId)
            val stored = withContext(Dispatchers.Default) { saved?.toResultData(store) }
            if (saved == null || stored == null) {
                if (saved != null) toast(R.string.live_scan_open_error)
                finish()
                return@launch
            }
            showSaved(saved, stored)
        }
    }

    private suspend fun showSaved(saved: LiveScanEntity, stored: LiveResultData) {
        species = saved.species()
        val wide = store.overviewPhoto(passId)
        val hasOverview = withContext(Dispatchers.IO) { wide.isFile }
        if (hasOverview) images.overview(wide.asLivePhoto(), null)
        binding.plantPage.status.root.isVisible = true
        showResult(stored, hasOverview)
        markSaved(saved.timestamp)
        showSpecies(searching = false)
        showChrome()
    }

    private fun ownsSession(live: LiveResultSession) = liveScans.isCurrent(live.owner)

    private fun canInteract() =
        !closing &&
            !isFinishing &&
            lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
            session?.let(::ownsSession) != false

    private fun bindActions() {
        binding.toolbar.setNavigationOnClickListener { back() }
        binding.toolbar.menu.findItem(R.id.action_delete).isVisible = false
        binding.toolbar.setOnMenuItemClickListener { item ->
            if (item.itemId == R.id.action_delete) confirmDelete()
            item.itemId == R.id.action_delete
        }
        binding.newScan.setOnClickListener { requestClose(true) }
        binding.previousLeaf.setOnClickListener { showLeaf(selected - 1) }
        binding.nextLeaf.setOnClickListener {
            val last = data?.rows?.lastIndex ?: -1
            if (selected < last) showLeaf(selected + 1) else showPlant()
        }
        binding.showLeaves.setOnClickListener { scrollTo(binding.plantPage.leavesCard) }
        binding.share.setOnClickListener { share() }
        for (page in listOf(binding.plantPage, binding.leafPage)) {
            page.symptomChecker.setOnClickListener {
                startActivity(Intent(this, SymptomCheckerActivity::class.java))
            }
            // Slides in once the verdict card is out of view, as on the regular page.
            page.root.setOnScrollChangeListener(
                NestedScrollView.OnScrollChangeListener { _, _, _, _, _ -> updateSticky() },
            )
        }
        onBackPressedDispatcher.addCallback(
            this,
            object : OnBackPressedCallback(true) {
                override fun handleOnBackPressed() = back()
            },
        )
    }

    private fun back() {
        if (selected < 0) requestClose(false) else showPlant()
    }

    private fun checkRunning(): Boolean {
        val stage = session?.stage?.value
        return stage != null && stage != ReviewStage.DONE
    }

    private fun requestClose(restart: Boolean) {
        if (!canInteract() || dialog?.isShowing == true) return
        if (!checkRunning()) {
            close(restart)
            return
        }
        dialog = AlertDialog.Builder(this)
            .setTitle(R.string.live_scan_check_in_progress_title)
            .setMessage(R.string.live_scan_check_in_progress_body)
            .setNegativeButton(R.string.live_scan_keep_checking, null)
            .setOnDismissListener { showLimit() }
            .setPositiveButton(if (restart) R.string.live_scan_new_scan else R.string.live_scan_close_anyway) { _, _ ->
                close(restart)
            }
            .show()
    }

    private fun close(restart: Boolean) {
        if (closing || isFinishing || isDestroyed) return
        closing = true
        val live = session
        val current = live == null || (ownsSession(live) && LiveSessionHolder.find(live.review.passId) === live)
        live?.let(LiveSessionHolder::close)
        if (restart && current) startActivity(Intent(this, LiveScanActivity::class.java))
        finish()
    }

    private fun render(live: LiveResultSession, stage: ReviewStage) {
        val done = stage == ReviewStage.DONE
        val checked = done || stage == ReviewStage.IDENTIFYING
        val frames = live.review.frames
        species = live.species?.let { LiveSpecies(it.scientificName, it.displayCommonName) }
        if (!checked) {
            watchedCheck = true
            content.checking(
                binding.plantPage,
                when {
                    stage == ReviewStage.SENDING -> getString(R.string.live_scan_sending)
                    frames.size == 1 -> getString(R.string.live_scan_checking_one)
                    else -> getString(R.string.live_scan_checking_leaves, frames.size)
                },
            )
            return
        }
        val denial = live.denial
        when {
            data != null -> Unit
            frames.isEmpty() -> showFailure(getString(R.string.live_scan_no_selection))
            denial != null && live.failed ->
                showFailure(MeteredAccessUi.body(this, denial), getString(MeteredAccessUi.title(denial)))
            live.failed -> showFailure(getString(R.string.live_scan_failed))
            else -> showResult(
                LiveResultData(live.leaves(), frames.map { frame -> { frame.jpeg } }),
                live.overview != null,
            )
        }
        showSpecies(searching = !done)
        showChrome()
    }

    private fun showFailure(body: String, title: String = getString(R.string.live_scan_could_not_judge)) {
        content.failed(binding.plantPage, title, body)
        binding.plantPage.photoCard.isVisible = session?.overview != null
    }

    private fun showResult(result: LiveResultData, hasOverview: Boolean) {
        data = result
        val page = binding.plantPage
        content.plant(page, result.combined)
        page.status.summary.isVisible = false
        val main = result.combined.main
        bindAppearance(page, main)
        val lead = result.rows.indexOfFirst { it.answer != null && it.answer === main }.coerceAtLeast(0)
        if (!hasOverview && result.rows.isNotEmpty()) {
            images.cover(result.photos[lead], result.leaves[lead].box, result.rows[lead])
        }
        bindFindings(page, result)
        page.leaves.removeAllViews()
        result.rows.forEachIndexed { index, row ->
            val item = addRow(page.leaves, index, result)
            item.rowTitle.text = getString(R.string.live_scan_leaf, index + 1, content.name(row.answer))
            item.rowDetail.text = content.detail(row)
            item.root.setOnClickListener { showLeaf(index) }
        }
        if (watchedCheck) {
            watchedCheck = false
            if (main != null) Haptics.success(this)
            listOf(
                page.status.root,
                page.diseasesCard,
                page.plan,
                page.treatmentCard,
                page.preventionCard,
                page.leavesCard,
            ).slideCardsIn()
        }
        if (selected in result.rows.indices) showLeaf(selected) else showPlant()
    }

    private fun addRow(container: LinearLayout, index: Int, result: LiveResultData): LiveResultRowBinding {
        val item = LiveResultRowBinding.inflate(layoutInflater, container, false)
        container.addView(item.root)
        images.thumbnail(item.thumbnail, result.photos[index], result.leaves[index].box)
        return item
    }

    private fun bindFindings(page: LiveResultPageBinding, result: LiveResultData) {
        page.diseases.removeAllViews()
        result.combined.diseases.forEach { disease ->
            val index = result.rows.indexOfFirst { it.id == disease.bestLeafId }
            val answer = result.rows.getOrNull(index)?.answer ?: return@forEach
            val item = addRow(page.diseases, index, result)
            item.rowTitle.text = content.name(answer)
            item.rowDetail.text = content.finding(disease, result.combined.checked)
            item.root.setOnClickListener { showAppearance(answer) }
        }
    }

    private fun bindAppearance(page: LiveResultPageBinding, answer: AnalysisResponse?) {
        page.status.appearance.setOnClickListener { answer?.let(::showAppearance) }
    }

    /** Example photo, description and guide link, in the dialog the regular page uses. */
    private fun showAppearance(answer: AnalysisResponse) {
        if (!canInteract() || supportFragmentManager.findFragmentByTag(APPEARANCE_TAG) != null) return
        val key = answer.classKey.orEmpty()
        DiseaseAppearanceDialog.newInstance(
            imageUrl = GuideDataProvider.exampleImageUrlForDisease(key),
            diseaseName = content.name(answer),
            description = content.description(answer),
            guideId = GuideDataProvider.guideIdForDisease(key),
        ).show(supportFragmentManager, APPEARANCE_TAG)
    }

    private fun showSpecies(searching: Boolean) {
        val note = if (searching) R.string.live_scan_plant_wait else R.string.live_scan_plant_failed
        content.species(binding.plantPage, species, note)
        if (selected >= 0) content.species(binding.leafPage, acceptedSpecies(), null)
    }

    /** As on the regular page, a leaf that could not be judged shows no species. */
    private fun acceptedSpecies() = species.takeIf { data?.rows?.getOrNull(selected)?.answer != null }

    /** Toolbar and bottom bar for the page in front. One button always leads to the next step. */
    private fun showChrome() {
        val result = data
        val leaf = selected >= 0
        val main = result?.combined?.main
        binding.toolbar.title = if (leaf && result != null) {
            getString(R.string.live_scan_leaf_position, selected + 1, result.rows.size)
        } else {
            getString(R.string.result_title)
        }
        val back = leaf || !checkRunning()
        binding.toolbar.setNavigationIcon(if (back) R.drawable.ic_back else R.drawable.ic_close)
        binding.toolbar.setNavigationContentDescription(if (leaf) R.string.live_scan_back else R.string.close)
        binding.toolbar.menu.findItem(R.id.action_delete).isVisible = savedAt != null && !leaf
        // Without a verdict the bottom bar already offers the new scan.
        binding.newScan.isVisible = main != null || leaf
        binding.leafActions.isVisible = leaf
        binding.plantActions.isVisible = !leaf
        binding.bottomBar.isVisible = true
        placeBottomInset()
        if (leaf) {
            binding.previousLeaf.isVisible = selected > 0
            val last = selected == result?.rows?.lastIndex
            binding.nextLeaf.setText(if (last) R.string.live_scan_back else R.string.live_scan_next)
        } else {
            bindNextStep(main)
            binding.showLeaves.isVisible = !result?.rows.isNullOrEmpty()
            binding.share.isVisible = !checkRunning() && (session != null || result != null)
            binding.share.contentDescription = getString(R.string.share)
        }
        updateSticky()
    }

    private fun bindNextStep(main: AnalysisResponse?) {
        val button = binding.nextStep
        if (main == null) {
            button.setText(R.string.live_scan_new_scan)
            button.setIconResource(R.drawable.ic_scan)
            button.setOnClickListener { requestClose(true) }
            return
        }
        button.setText(if (main.isHealthy) R.string.care_plan_title else R.string.cure_plan_title)
        button.setIconResource(if (main.isHealthy) R.drawable.ic_care else R.drawable.ic_treatment)
        button.setOnClickListener {
            binding.plantPage.plan.expand()
            scrollTo(binding.plantPage.plan)
        }
    }

    private fun scrollTo(view: View) {
        // After the layout pass that an expanding card asks for.
        view.post { binding.plantPage.root.smoothScrollTo(0, view.top) }
    }

    private fun updateSticky() {
        val page = if (selected >= 0) binding.leafPage else binding.plantPage
        val card = page.status
        binding.stickyName.text = card.finding.text
        binding.stickyValue.text = card.measureValue.text
        binding.stickyHeader.isVisible = data != null && page.root.scrollY > card.root.bottom
    }

    private fun showPlant() {
        selected = -1
        images.reset()
        binding.plantPage.root.isVisible = true
        binding.leafPage.root.isVisible = false
        showChrome()
    }

    private fun showLeaf(index: Int) {
        val result = data ?: return
        val row = result.rows.getOrNull(index) ?: return
        selected = index
        binding.plantPage.root.isVisible = false
        binding.leafPage.root.isVisible = true
        images.leaf(result.photos[index], result.leaves[index].box, row)
        content.leaf(binding.leafPage, row)
        content.species(binding.leafPage, acceptedSpecies(), null)
        bindAppearance(binding.leafPage, row.answer)
        bindViewer()
        binding.leafPage.root.scrollTo(0, 0)
        showChrome()
    }

    private fun showSaveState(live: LiveResultSession, state: SaveState) {
        when (state) {
            SaveState.NONE -> Unit
            SaveState.SAVED -> {
                markSaved(System.currentTimeMillis())
                showChrome()
            }
            SaveState.FAILED -> if (!live.saveErrorShown) {
                live.saveErrorShown = true
                toast(R.string.live_scan_save_error)
            }
        }
    }

    private fun markSaved(timestamp: Long) {
        savedAt = timestamp
        val summary = binding.plantPage.status.summary
        summary.text = getString(R.string.live_scan_saved_line, ImageUtils.formatRelativeTime(this, timestamp))
        summary.isVisible = true
        bindViewer()
    }

    /** The full-screen viewer reads files, so the photos open once the scan is saved. */
    private fun bindViewer() {
        val count = data?.rows?.size ?: 0
        if (savedAt == null || count == 0) return
        for (page in listOf(binding.plantPage, binding.leafPage)) {
            page.photoCard.contentDescription = getString(R.string.result_photo_open_cd)
            page.photoCard.setOnClickListener { openPhotos(count, page) }
        }
    }

    private fun openPhotos(count: Int, page: LiveResultPageBinding) {
        val index = selected
        lifecycleScope.launch {
            val leaves = List(count) { store.leafPhoto(passId, it) }
            val files = withContext(Dispatchers.IO) {
                (listOf(store.overviewPhoto(passId)) + leaves).filter { it.isFile }
            }
            val start = if (index < 0) 0 else files.indexOf(leaves[index])
            if (files.isEmpty() || start < 0) return@launch
            PhotoViewerActivity.open(this@LiveResultActivity, files.map { it.path }, start, page.photoCard)
        }
    }

    private fun confirmDelete() {
        if (!canInteract() || dialog?.isShowing == true) return
        dialog = MaterialAlertDialogBuilder(this)
            .setTitle(R.string.delete_scan)
            .setMessage(R.string.delete_scan_confirm)
            .setPositiveButton(R.string.delete) { _, _ ->
                lifecycleScope.launch {
                    store.delete(passId)
                    close(false)
                }
            }
            .setNegativeButton(R.string.cancel, null)
            .show()
    }

    private fun share() {
        if (!canInteract()) return
        val text = data?.let { content.shareText(it, species) }
        val live = session
        if (live != null) {
            shareLiveReport(live.review.report, text) { canInteract() && !checkRunning() }
            return
        }
        lifecycleScope.launch {
            val report = store.reportFile(passId)
            // Scans saved by the first builds have no report.
            val kept = withContext(Dispatchers.IO) { report.isFile }
            when {
                !canInteract() -> Unit
                kept -> shareLiveReport(report::readBytes, text) { canInteract() }
                text != null -> shareLiveText(text)
            }
        }
    }

    private fun toast(message: Int) = Toast.makeText(this, message, Toast.LENGTH_SHORT).show()

    private fun showLimit() {
        val live = session ?: return
        if (!canInteract() || dialog?.isShowing == true || live.limitShown) return
        val error = live.denial ?: return
        val popup = MeteredAccessUi.createDialog(this, error) ?: return
        limit = popup
        live.limitShown = true
        popup.show()
    }

    override fun onPause() {
        super.onPause()
        if (limit?.isShowing == true) {
            session?.limitShown = false
            limit?.dismiss()
        }
        limit = null
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putInt(LEAF_INDEX, selected)
        super.onSaveInstanceState(outState)
    }

    override fun onDestroy() {
        dialog?.dismiss()
        if (::images.isInitialized) images.reset()
        if (isFinishing || !isChangingConfigurations) session?.let(LiveSessionHolder::close)
        super.onDestroy()
    }

    companion object {
        private const val PASS_ID = "live_pass"
        private const val LEAF_INDEX = "selected_leaf"
        private const val APPEARANCE_TAG = "disease_appearance"

        /** Opens the pass in memory, or the saved scan with this id. */
        internal fun intent(context: Context, passId: String): Intent =
            Intent(context, LiveResultActivity::class.java).putExtra(PASS_ID, passId)
    }
}
