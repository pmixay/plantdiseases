package com.plantdiseases.app.ui.live

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.View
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
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.GuideDataProvider
import com.plantdiseases.app.data.local.LiveScanEntity
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.repository.ForumRepository
import com.plantdiseases.app.data.repository.LiveScanRepository
import com.plantdiseases.app.data.repository.LiveScanStore
import com.plantdiseases.app.data.repository.PlantRepository
import com.plantdiseases.app.databinding.ActivityLiveResultBinding
import com.plantdiseases.app.databinding.LiveResultPageBinding
import com.plantdiseases.app.databinding.LiveResultRowBinding
import com.plantdiseases.app.ui.account.AccountActivity
import com.plantdiseases.app.ui.common.MeteredAccessUi
import com.plantdiseases.app.ui.common.refusedAGuest
import com.plantdiseases.app.ui.garden.DoctorChatSheet
import com.plantdiseases.app.ui.garden.PhotoViewerActivity
import com.plantdiseases.app.ui.result.DiseaseAppearanceDialog
import com.plantdiseases.app.ui.result.slideCardsIn
import com.plantdiseases.app.ui.symptom.SymptomCheckerActivity
import com.plantdiseases.app.util.ConnectivityObserver
import com.plantdiseases.app.util.Haptics
import com.plantdiseases.app.util.ImageUtils
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.enableWhileOnline
import com.plantdiseases.app.util.live.LiveComparison
import com.plantdiseases.app.util.live.LiveResultData
import com.plantdiseases.app.util.live.LiveResultSession
import com.plantdiseases.app.util.live.LiveSessionHolder
import com.plantdiseases.app.util.live.ResendState
import com.plantdiseases.app.util.live.ReviewStage
import com.plantdiseases.app.util.live.SaveState
import com.plantdiseases.app.util.live.asLivePhoto
import com.plantdiseases.app.util.live.compareLiveScans
import com.plantdiseases.app.util.live.toResultData
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The result of one live scan: the page of a photo scan, for several leaves.
 *
 * It opens on the pass in [LiveSessionHolder] while that lives, and otherwise on
 * the saved scan with the same pass id: from the gallery or a plant's page, or
 * after process death. A saved scan needs no account, sends no photos and costs nothing.
 *
 * A pass opens with every leaf still being checked, and its rows fill in as the
 * answers arrive. The plant's verdict comes only after the last one.
 */
@AndroidEntryPoint
class LiveResultActivity : AppCompatActivity() {
    @Inject lateinit var liveScans: LiveScanRepository

    @Inject lateinit var store: LiveScanStore

    @Inject lateinit var auth: AuthRepository

    @Inject lateinit var forum: ForumRepository

    @Inject lateinit var plants: PlantRepository

    @Inject lateinit var connectivity: ConnectivityObserver

    private lateinit var binding: ActivityLiveResultBinding
    private lateinit var images: LiveResultImages
    private val content by lazy { LiveResultContent(this) }
    private var session: LiveResultSession? = null
    private var passId = ""

    /** The leaves with the answers so far. */
    private var data: LiveResultData? = null
    private val leafRows = mutableListOf<LeafRow>()

    /** The verdict is on the page. It is final, so it is bound once and an opened card stays open. */
    private var settled = false

    /** What the leaf page shows. An update that leaves it unchanged keeps the photo and its highlights. */
    private var shownLeaf: List<Any?>? = null
    private lateinit var garden: LiveResultGarden

    /** The garden plant of the saved scan, and how this scan compares with that plant's scan before it. */
    private var plantId: Long? = null
    private var comparison: LiveComparison? = null
    private var staffTools = false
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
        garden = LiveResultGarden(this, plants, store, passId, ::loadPlant).also { it.register() }
        selected = savedInstanceState?.getInt(LEAF_INDEX, -1) ?: -1
        bindActions()
        loadStaffTools()
        if (live != null) follow(live) else openSaved()
    }

    /** The JSON report is for staff admins. Everybody else shares the text alone. */
    private fun loadStaffTools() {
        lifecycleScope.launch {
            auth.state.map { (it as? AuthState.Authenticated)?.session?.sessionId }
                .distinctUntilChanged()
                .collectLatest { account ->
                    val staff = if (account == null) null else forum.staffMe().getOrNull()
                    staffTools = LiveAccess.remembered(this@LiveResultActivity, staff).staffTools
                    if (data != null) showChrome()
                }
        }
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
            combine(live.data, live.stage, live.resend) { _, _, _ -> }.collect {
                if (!closing && !isFinishing) render(live)
            }
        }
        lifecycleScope.launch {
            // A refused guest has signed in by now, so the pass has an account to go out with.
            live.resend.collect { if (it == ResendState.OFFERED && live.failed) live.resend() }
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
        data = stored
        val wide = store.overviewPhoto(passId)
        val hasOverview = withContext(Dispatchers.IO) { wide.isFile }
        if (hasOverview) images.overview(wide.asLivePhoto(), null)
        binding.plantPage.status.root.isVisible = true
        savedAt = saved.timestamp
        showRows(stored)
        showVerdict(stored, hasOverview)
        showSpecies(R.string.live_scan_plant_failed)
        loadPlant()
        if (selected in stored.rows.indices) showLeaf(selected) else showPlant()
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
        binding.plantPage.status.action.setOnClickListener { sendAgain() }
        binding.plantPage.askDoctor.setOnClickListener { askDoctor() }
        binding.plantPage.addToGarden.setOnClickListener { addToGarden() }
        enableWhileOnline(connectivity.isOnline, binding.plantPage.askDoctor)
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

    /** Some leaf has no final answer yet. */
    private fun checkingLeaves(): Boolean {
        val stage = session?.stage?.value
        return stage == ReviewStage.SENDING || stage == ReviewStage.CHECKING
    }

    /** Closing now would lose the scan. Once it is saved, only the species can still be missing. */
    private fun checkRunning(): Boolean {
        val live = session ?: return false
        return live.stage.value != ReviewStage.DONE && live.saved.value == SaveState.NONE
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
        if (restart && current) {
            // A scan started from a plant's page is followed by another scan of that plant.
            startActivity(LiveScanActivity.intent(this, live?.plantId))
        }
        finish()
    }

    private fun render(live: LiveResultSession) {
        val stage = live.stage.value
        if (stage == ReviewStage.CLOSED) {
            finish()
            return
        }
        val result = live.data.value
        val page = binding.plantPage
        val hasOverview = live.overview != null
        data = result
        page.photoCard.isVisible = hasOverview || result.complete
        showRows(result)
        when {
            result.rows.isEmpty() ->
                content.failed(page, getString(R.string.live_scan_could_not_judge), getString(R.string.live_scan_no_selection))
            result.complete -> showVerdict(result, hasOverview)
            live.failed -> showFailure(live.denial)
            else -> {
                watchedCheck = true
                content.checking(page, result, live.resend.value)
            }
        }
        showSpecies(
            when {
                live.failed || !hasOverview || live.resend.value != ResendState.NONE -> null
                stage == ReviewStage.DONE -> R.string.live_scan_plant_failed
                else -> R.string.live_scan_plant_wait
            },
        )
        // A failed check is explained on the plant page.
        if (selected in result.rows.indices && !live.failed) showLeaf(selected) else showPlant()
    }

    private fun showFailure(denial: Throwable?) {
        val page = binding.plantPage
        if (denial == null) {
            content.failed(page, getString(R.string.live_scan_could_not_judge), getString(R.string.live_scan_failed))
            return
        }
        val guest = denial.refusedAGuest()
        val body = MeteredAccessUi.body(this, denial)
        val kept = if (guest) "\n" + getString(R.string.live_scan_sign_in_note) else ""
        content.failed(page, getString(MeteredAccessUi.title(denial)), body + kept)
        content.action(page, R.string.metered_sign_in.takeIf { guest })
    }

    /** The button of the verdict card: a guest signs in, anybody else sends the same photos once more. */
    private fun sendAgain() {
        val live = session ?: return
        if (!canInteract()) return
        if (live.denial != null) startActivity(AccountActivity.intent(this)) else live.resend()
    }

    /** One row for each leaf from the start. Only what changed is loaded again. */
    private fun showRows(result: LiveResultData) {
        val page = binding.plantPage
        if (leafRows.size != result.rows.size) {
            page.leaves.removeAllViews()
            leafRows.clear()
            result.rows.indices.mapTo(leafRows) { index ->
                val row = LeafRow(LiveResultRowBinding.inflate(layoutInflater, page.leaves, true))
                row.binding.root.setOnClickListener { showLeaf(index) }
                row
            }
        }
        result.rows.forEachIndexed { index, row ->
            val item = leafRows[index]
            item.binding.rowTitle.text = content.title(index, row)
            item.binding.rowDetail.text = content.detail(row)
            item.binding.rowDetail.isVisible = item.binding.rowDetail.text.isNotBlank()
            if (item.view != row.view) {
                item.view = row.view
                item.loading?.cancel()
                item.loading = images.thumbnail(item.binding.thumbnail, result.photo(index), row.box)
            }
        }
        val failed = session?.failed == true
        page.leavesCard.isVisible = if (failed) result.rows.any { it.answer != null } else result.rows.isNotEmpty()
    }

    private fun showVerdict(result: LiveResultData, hasOverview: Boolean) {
        if (settled) return
        settled = true
        val page = binding.plantPage
        content.plant(page, result.combined)
        val main = result.combined.main
        bindAppearance(page, main)
        val lead = result.rows.indexOfFirst { it.vote != null && it.vote === main }.coerceAtLeast(0)
        if (!hasOverview && result.rows.isNotEmpty()) {
            images.cover(result.photo(lead), result.rows[lead].box, result.rows[lead])
        }
        bindFindings(page, result)
        bindSaved()
        bindGarden()
        if (watchedCheck) {
            watchedCheck = false
            if (main != null) Haptics.success(this)
            listOf(
                page.status.root,
                page.actions,
                page.diseasesCard,
                page.plan,
                page.treatmentCard,
                page.preventionCard,
            ).slideCardsIn()
        }
    }

    private fun bindFindings(page: LiveResultPageBinding, result: LiveResultData) {
        page.diseases.removeAllViews()
        result.combined.diseases.forEach { disease ->
            val index = result.rows.indexOfFirst { it.id == disease.bestLeafId }
            val answer = result.rows.getOrNull(index)?.vote ?: return@forEach
            val item = LiveResultRowBinding.inflate(layoutInflater, page.diseases, true)
            images.thumbnail(item.thumbnail, result.photo(index), result.rows[index].box)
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

    /** The plant's species, or the line [note] while there is none. */
    private fun showSpecies(note: Int?) {
        content.species(binding.plantPage, data?.species, note)
        if (selected >= 0) content.species(binding.leafPage, acceptedSpecies(), null)
    }

    /** As on the regular page, a leaf that could not be judged shows no species. */
    private fun acceptedSpecies() = data?.species.takeIf { data?.rows?.getOrNull(selected)?.answer != null }

    /** The plant's result. Before the last answer there is none. */
    private fun verdict() = data?.takeIf { it.complete }?.combined

    /** Toolbar and bottom bar for the page in front. One button always leads to the next step. */
    private fun showChrome() {
        val result = data
        val leaf = selected >= 0
        val main = verdict()?.main
        val checking = checkingLeaves()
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
        binding.newScan.isVisible = !checking && (main != null || leaf)
        binding.leafActions.isVisible = leaf
        binding.plantActions.isVisible = !leaf
        binding.bottomBar.isVisible = leaf || !checking
        placeBottomInset()
        if (leaf) {
            binding.previousLeaf.isVisible = selected > 0
            val last = selected == result?.rows?.lastIndex
            binding.nextLeaf.setText(if (last) R.string.live_scan_back else R.string.live_scan_next)
        } else {
            bindNextStep(main)
            binding.showLeaves.isVisible = binding.plantPage.leavesCard.isVisible
            binding.share.isVisible = staffTools || (verdict()?.checked ?: 0) > 0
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
        shownLeaf = null
        images.reset()
        binding.plantPage.root.isVisible = true
        binding.leafPage.root.isVisible = false
        showChrome()
    }

    private fun showLeaf(index: Int) {
        val result = data ?: return
        val row = result.rows.getOrNull(index) ?: return
        val opened = selected != index || shownLeaf == null
        selected = index
        binding.plantPage.root.isVisible = false
        binding.leafPage.root.isVisible = true
        val next = listOf(index, row.view, row.answer, row.certain, row.waiting, row.reason)
        if (next != shownLeaf) {
            shownLeaf = next
            images.leaf(result.leafPhotos(index), row)
            content.leaf(binding.leafPage, row)
            bindAppearance(binding.leafPage, row.answer)
        }
        content.species(binding.leafPage, acceptedSpecies(), null)
        bindViewer()
        if (opened) binding.leafPage.root.scrollTo(0, 0)
        showChrome()
    }

    private fun showSaveState(live: LiveResultSession, state: SaveState) {
        when (state) {
            SaveState.NONE -> Unit
            SaveState.SAVED -> {
                data = live.data.value
                savedAt = live.savedAt
                bindSaved()
                bindGarden()
                loadPlant()
                showChrome()
            }
            SaveState.FAILED -> if (!live.saveErrorShown) {
                live.saveErrorShown = true
                toast(R.string.live_scan_save_error)
            }
        }
    }

    /** Repeated by whichever comes last, the verdict or the saved row. */
    private fun bindSaved() {
        val time = savedAt ?: return
        if (!settled) return
        val summary = binding.plantPage.status.summary
        summary.text = getString(R.string.live_scan_saved_line, ImageUtils.formatRelativeTime(this, time))
        summary.isVisible = true
        bindViewer()
    }

    /** The saved row knows the plant: it may have been deleted since the scan was started from its page. */
    private fun loadPlant() {
        val rows = data?.rows ?: return
        lifecycleScope.launch {
            val saved = store.find(passId) ?: return@launch
            val previous = saved.plantId?.let { store.previousFor(it, saved.timestamp) }
            plantId = saved.plantId
            comparison = previous?.let { withContext(Dispatchers.Default) { compareLiveScans(rows, it) } }
            bindGarden()
        }
    }

    /** What the scan means for its garden plant, and the two ways on from a verdict. */
    private fun bindGarden() {
        val result = data?.takeIf { settled } ?: return
        val page = binding.plantPage
        content.facts(page, result, comparison)
        page.actions.isVisible = result.combined.main != null
        page.addToGarden.isVisible = savedAt != null
        page.addToGarden.setText(if (plantId == null) R.string.add_to_garden else R.string.added_to_garden)
    }

    private fun addToGarden() {
        val result = data ?: return
        if (canInteract()) garden.pick(result.species, plantTitle(result))
    }

    /** The species in the page's language, or the main finding, as a photo scan names its plant. */
    private fun plantTitle(result: LiveResultData) =
        content.speciesName(result) ?: content.name(result.combined.main)

    private fun askDoctor() {
        val result = data ?: return
        val context = LiveDoctorContext.of(passId, plantTitle(result), result) ?: return
        if (!canInteract()) return
        Haptics.tick(this)
        lifecycleScope.launch {
            val plant = plantId?.let { plants.getPlant(it) }
            if (canInteract()) DoctorChatSheet.show(supportFragmentManager, context, plant)
        }
    }

    /** The full-screen viewer reads files, so the photos open once the scan is saved. */
    private fun bindViewer() {
        if (savedAt == null || data?.rows.isNullOrEmpty()) return
        for (page in listOf(binding.plantPage, binding.leafPage)) {
            page.photoCard.contentDescription = getString(R.string.result_photo_open_cd)
            page.photoCard.setOnClickListener { openPhotos(page) }
        }
    }

    private fun openPhotos(page: LiveResultPageBinding) {
        val result = data ?: return
        val index = selected
        val view = images.shownView
        lifecycleScope.launch {
            val leaves = result.leaves.mapIndexed { i, leaf ->
                listOfNotNull(store.leafPhoto(passId, i), leaf.second?.let { store.secondPhoto(passId, i) })
            }
            val files = withContext(Dispatchers.IO) {
                (listOf(store.overviewPhoto(passId)) + leaves.flatten()).filter { it.isFile }
            }
            val start = if (index < 0) 0 else files.indexOf(leaves[index].run { getOrNull(view) ?: first() })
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

    /** The readable result, or null while there is none. */
    private fun verdictText() = data?.takeIf { it.complete }?.let(content::shareText)

    private fun share() {
        if (!canInteract()) return
        val text = verdictText()
        val live = session
        if (!staffTools) {
            if (text != null) shareLiveText(text)
            return
        }
        if (live != null) {
            shareLiveReport(live.review.report, text) { canInteract() }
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
        // The guest is back with an account, and the pass is about to go out again.
        if (error.refusedAGuest() && auth.state.value is AuthState.Authenticated) return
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

    private class LeafRow(val binding: LiveResultRowBinding) {
        /** The photo in the thumbnail, or -1 before the first one. */
        var view = -1
        var loading: Job? = null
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
