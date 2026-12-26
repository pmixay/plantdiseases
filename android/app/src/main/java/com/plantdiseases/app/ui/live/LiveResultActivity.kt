package com.plantdiseases.app.ui.live

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.View
import android.widget.LinearLayout
import android.widget.Toast
import androidx.activity.OnBackPressedCallback
import androidx.annotation.DrawableRes
import androidx.annotation.StringRes
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.children
import androidx.core.view.isVisible
import androidx.core.view.updatePadding
import androidx.core.widget.NestedScrollView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.plantdiseases.app.MainActivity
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.GuideDataProvider
import com.plantdiseases.app.data.local.LiveScanEntity
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.StaffMe
import com.plantdiseases.app.data.repository.ForumRepository
import com.plantdiseases.app.data.repository.LiveScanRepository
import com.plantdiseases.app.data.repository.LiveScanStore
import com.plantdiseases.app.data.repository.PlantRepository
import com.plantdiseases.app.databinding.ActivityLiveResultBinding
import com.plantdiseases.app.databinding.LiveResultPageBinding
import com.plantdiseases.app.databinding.LiveResultRowBinding
import com.plantdiseases.app.databinding.LiveResultWaitingPhotoBinding
import com.plantdiseases.app.ui.account.AccountActivity
import com.plantdiseases.app.ui.common.MeteredAccessUi
import com.plantdiseases.app.ui.common.refusedAGuest
import com.plantdiseases.app.ui.garden.PhotoViewerActivity
import com.plantdiseases.app.ui.result.DiseaseAppearanceDialog
import com.plantdiseases.app.ui.result.slideCardsIn
import com.plantdiseases.app.ui.symptom.SymptomCheckerActivity
import com.plantdiseases.app.util.ConnectivityObserver
import com.plantdiseases.app.util.Haptics
import com.plantdiseases.app.util.ImageUtils
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.enableWhileOnline
import com.plantdiseases.app.util.live.LivePhoto
import com.plantdiseases.app.util.live.LiveProblem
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
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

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

    @Inject lateinit var forum: ForumRepository

    @Inject lateinit var plants: PlantRepository

    @Inject lateinit var connectivity: ConnectivityObserver

    private lateinit var binding: ActivityLiveResultBinding
    private lateinit var images: LiveResultImages
    private val content by lazy { LiveResultContent(this) }
    private var session: LiveResultSession? = null
    private var passId = ""

    /** The plant whose page the scan was started or opened from. Another scan from here is of the same plant. */
    private val plantId
        get() = LiveScanActivity.EXTRA_PLANT_ID.let { if (intent.hasExtra(it)) intent.getLongExtra(it, 0L) else null }

    /** Set once leaf answers can be shown. The plant has a verdict only when it is complete. */
    private var data: LiveResultData? = null
    private val leafRows = mutableListOf<LiveResultRowBinding>()

    /** What the leaf page shows. An update that leaves it unchanged keeps the photo and its highlights. */
    private var shownLeaf: List<Any?>? = null
    private lateinit var garden: LiveResultGarden
    private var species: LiveSpecies? = null
    private var selected = -1
    private var savedAt: Long? = null
    private var bottomInset = 0
    private var watchedCheck = false
    private var dialog: AlertDialog? = null
    private var limit: AlertDialog? = null
    private var closing = false

    /** What the server just said about the signed-in account. Null for a guest, offline and until then. */
    private var role: StaffMe? = null
    private var sharing: Job? = null

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        passId = intent.getStringExtra(PASS_ID).orEmpty()
        val live = LiveSessionHolder.find(passId)
        live?.watched = true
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
        garden = LiveResultGarden(
            this,
            binding.plantPage,
            content,
            plants,
            store,
            passId,
            species = { species },
            canInteract = ::canInteract,
        ).also { it.register() }
        selected = savedInstanceState?.getInt(LEAF_INDEX, -1) ?: -1
        bindActions()
        if (live != null) follow(live) else openSaved()
        followRole()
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
        live.overview?.let { wide ->
            images.overview({ wide }) { bitmap ->
                val size = live.review.report.inputSize
                live.outlines ?: size?.let { images.detect(bitmap, it) }.orEmpty().also { live.outlines = it }
            }
        }
        lifecycleScope.launch {
            auth.state.collect {
                if (!ownsSession(live)) {
                    close(false)
                } else if (live.denial != null) {
                    // A refused guest may be back with an account.
                    render(live, live.stage.value)
                }
            }
        }
        live.start(liveScans, store, LocaleHelper.getSavedLanguage(this))
        lifecycleScope.launch {
            combine(live.stage, live.answered, live.waitingForNetwork) { _, _, _ -> }.collect {
                render(live, live.stage.value)
            }
        }
        lifecycleScope.launch {
            live.sent.collect { share ->
                val measured = !live.stage.value.answered && live.answered.value == 0
                if (measured) binding.plantPage.status.measureBar.progress = (share * 100).toInt()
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
    }

    /** Asks for the role once per page and account. A sign-out takes it away at once. */
    private fun followRole() {
        lifecycleScope.launch {
            auth.state
                .map { (it as? AuthState.Authenticated)?.session?.sessionId }
                .distinctUntilChanged()
                .collectLatest { account ->
                    role = null
                    if (account != null) role = forum.staffMe().getOrNull()
                    if (role.seesLiveReport()) session?.sendReport(store)
                    if (data != null || session?.stage?.value?.answered == true) showChrome()
                }
        }
    }

    private fun openSaved() {
        binding.plantPage.status.root.isVisible = false
        binding.plantPage.skeleton.isVisible = true
        lifecycleScope.launch {
            val saved = store.find(passId)
            val stored = withContext(Dispatchers.Default) { saved?.toResultData(store) }
            if (saved == null || stored == null) {
                // Also a check that ended with the app's process: its photos were only in memory.
                toast(R.string.live_scan_open_error)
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
        if (hasOverview) images.overview(wide.asLivePhoto()) { emptyList() }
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

    private fun checkRunning() = session?.stage?.value?.running == true

    /** The photos on this page can go out again: a paid check goes on, or a refused guest has signed in. */
    private fun canResend(): Boolean {
        val live = session ?: return false
        return live.problem?.canResend == true || (live.denial?.refusedAGuest() == true && signedIn())
    }

    /** Closing the page now would end a check that can still give a result. */
    private fun unfinished() = checkRunning() || canResend()

    private fun requestClose(restart: Boolean) {
        if (!canInteract() || dialog?.isShowing == true) return
        if (!unfinished()) {
            close(restart)
            return
        }
        dialog = MaterialAlertDialogBuilder(this)
            .setTitle(R.string.live_scan_check_in_progress_title)
            .setMessage(R.string.live_scan_check_in_progress_body)
            // A check that has stopped goes on with this. A running one needs nothing.
            .setNegativeButton(R.string.live_scan_keep_checking) { _, _ -> resend() }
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
        if (restart && current) startActivity(LiveScanActivity.intent(this, plantId))
        finish()
    }

    private fun render(live: LiveResultSession, stage: ReviewStage) {
        if (closing || isFinishing) return
        if (stage == ReviewStage.CLOSED) {
            finish()
            return
        }
        val page = binding.plantPage
        val problem = live.problem
        // The person watches and does not touch the phone, and Android may stop an app in the background.
        binding.root.keepScreenOn = stage.running
        // "The check is not finished" must not outlive the check.
        if (!unfinished()) dialog?.dismiss()
        species = live.species?.let { LiveSpecies(it.scientificName, it.displayCommonName) }
        when {
            !stage.answered -> {
                watchedCheck = true
                page.photoCard.isVisible = live.overview != null
                showWaitingPhotos(live)
                content.checking(page, stage, live.review.frames.size, live.answered.value)
                showAnswers(live)
            }
            problem != null -> {
                page.photoCard.isVisible = live.overview != null
                showWaitingPhotos(live)
                showAnswers(live)
                showFailure(live, problem)
                // What happened is explained on the plant page.
                if (selected >= 0) showPlant()
            }
            verdict() == null -> showResult(resultOf(live, complete = true), live.overview != null)
        }
        if (verdict() != null) showSpecies(searching = stage != ReviewStage.DONE)
        showChrome()
    }

    private fun resultOf(live: LiveResultSession, complete: Boolean): LiveResultData {
        val photos = live.photos()
        return LiveResultData(
            leaves = live.leaves(),
            photos = photos.map { it.first() },
            sides = photos.map { it.drop(1) },
            complete = complete,
            checking = live.stage.value.running && !complete,
        )
    }

    /** The leaves answered so far. The plant has no verdict before the last one. */
    private fun showAnswers(live: LiveResultSession) {
        val some = live.answered.value > 0
        binding.plantPage.leavesCard.isVisible = some
        data = if (some) resultOf(live, complete = false) else null
        data?.let(::showRows)
        when {
            selected < 0 -> Unit
            some -> showLeaf(selected)
            else -> showPlant()
        }
    }

    /** The plant's result, once every leaf is checked. */
    private fun verdict() = data?.takeIf { it.complete }?.combined

    private fun showWaitingPhotos(live: LiveResultSession) {
        val container = binding.plantPage.waitingPhotos
        if (container.childCount > 0) return
        live.review.frames.withIndex().chunked(WAITING_COLUMNS).forEach { frames ->
            val row = LinearLayout(this).apply { weightSum = WAITING_COLUMNS.toFloat() }
            container.addView(row, LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT)
            for ((index, frame) in frames) {
                val photo = LiveResultWaitingPhotoBinding.inflate(layoutInflater, row, false).root
                row.addView(photo)
                images.thumbnail(photo, index, { frame.jpeg }, frame.box)
            }
        }
    }

    private fun showFailure(live: LiveResultSession, problem: LiveProblem) {
        val denial = live.denial
        val title = denial?.let { getString(MeteredAccessUi.title(it)) } ?: content.problemTitle(problem)
        val body = when {
            live.waitingForNetwork.value -> getString(R.string.live_scan_wait_network)
            denial == null -> content.problemBody(problem)
            !denial.refusedAGuest() -> MeteredAccessUi.body(this, denial)
            signedIn() -> getString(R.string.live_scan_signed_in_note)
            else -> MeteredAccessUi.body(this, denial) + "\n" + getString(R.string.live_scan_sign_in_note)
        }
        content.failed(binding.plantPage, problem, title, body)
    }

    private fun signedIn() = auth.state.value is AuthState.Authenticated

    private fun showResult(result: LiveResultData, hasOverview: Boolean) {
        data = result
        val page = binding.plantPage
        page.photoCard.isVisible = true
        content.plant(page, result.combined)
        page.status.summary.isVisible = false
        val main = result.combined.main
        bindAppearance(page, main)
        val lead = result.rows.indexOfFirst { it.answer != null && it.answer === main }.coerceAtLeast(0)
        if (!hasOverview && result.rows.isNotEmpty()) {
            images.cover(result.photos[lead], result.leaves[lead].box, result.rows[lead])
        }
        bindFindings(page, result)
        showRows(result)
        garden.show(result, saved = false)
        savedAt?.let(::markSaved)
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
                page.leavesCard,
            ).slideCardsIn()
        }
        if (selected in result.rows.indices) showLeaf(selected) else showPlant()
    }

    /** One row for each leaf. Only its text changes when an answer comes in. */
    private fun showRows(result: LiveResultData) {
        if (leafRows.isEmpty()) {
            result.rows.indices.mapTo(leafRows) { index ->
                addRow(binding.plantPage.leaves, index, result).also { item ->
                    item.root.setOnClickListener { showLeaf(index) }
                }
            }
        }
        for ((index, item) in leafRows.withIndex()) {
            val row = result.rows[index]
            item.rowTitle.text = content.title(index, row)
            item.rowDetail.text = content.detail(row)
            item.rowDetail.isVisible = item.rowDetail.text.isNotEmpty()
        }
    }

    private fun addRow(container: LinearLayout, index: Int, result: LiveResultData): LiveResultRowBinding {
        val item = LiveResultRowBinding.inflate(layoutInflater, container, false)
        container.addView(item.root)
        images.thumbnail(item.thumbnail, index, result.photos[index], result.leaves[index].box)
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
        val main = verdict()?.main
        val answered = session?.stage?.value?.answered != false
        binding.toolbar.title = if (leaf && result != null) {
            getString(R.string.live_scan_leaf_position, selected + 1, result.rows.size)
        } else {
            getString(R.string.result_title)
        }
        val back = leaf || !unfinished()
        binding.toolbar.setNavigationIcon(if (back) R.drawable.ic_back else R.drawable.ic_close)
        binding.toolbar.setNavigationContentDescription(if (leaf) R.string.live_scan_back else R.string.close)
        binding.toolbar.menu.findItem(R.id.action_delete).isVisible = savedAt != null && !leaf
        // Without a verdict the bottom bar already offers the new scan, unless it sends the photos again.
        val otherStep = main != null || leaf || canResend()
        binding.newScan.isVisible = answered && otherStep && mayScanLive()
        binding.leafActions.isVisible = leaf
        binding.plantActions.isVisible = !leaf
        binding.bottomBar.isVisible = answered || leaf
        placeBottomInset()
        if (leaf) {
            binding.previousLeaf.isVisible = selected > 0
            val last = selected == result?.rows?.lastIndex
            binding.nextLeaf.setText(if (last) R.string.live_scan_back else R.string.live_scan_next)
        } else {
            bindNextStep(main)
            binding.showLeaves.isVisible = !result?.rows.isNullOrEmpty()
            // A failed check has nothing to read, only the report of the pass.
            binding.share.isVisible = !checkRunning() && (verdict() != null || (session != null && role.seesLiveReport()))
        }
        updateSticky()
    }

    /** A pass in memory was started by somebody who may scan. A saved one opens for everybody. */
    private fun mayScanLive() = session != null || LiveAccess.remembered(this, role).canScan

    private fun bindNextStep(main: AnalysisResponse?) {
        val problem = session?.problem
        when {
            main != null -> nextStep(
                if (main.isHealthy) R.string.care_plan_title else R.string.cure_plan_title,
                if (main.isHealthy) R.drawable.ic_care else R.drawable.ic_treatment,
            ) {
                binding.plantPage.plan.expand()
                scrollTo(binding.plantPage.plan)
            }
            canResend() -> nextStep(R.string.live_scan_send_again, R.drawable.ic_send) { resend() }
            session?.denial?.refusedAGuest() == true -> nextStep(R.string.metered_sign_in, R.drawable.ic_profile) {
                if (canInteract()) startActivity(AccountActivity.intent(this))
            }
            // Another live scan today would end the same way.
            problem == LiveProblem.LIMIT || problem == LiveProblem.NETWORK_LIMIT || !mayScanLive() ->
                nextStep(R.string.live_scan_photo_scan, R.drawable.ic_scan) { openPhotoScan() }
            else -> nextStep(R.string.live_scan_new_scan, R.drawable.ic_live_scan) { requestClose(true) }
        }
    }

    private fun nextStep(@StringRes label: Int, @DrawableRes icon: Int, action: () -> Unit) {
        binding.nextStep.setText(label)
        binding.nextStep.setIconResource(icon)
        binding.nextStep.setOnClickListener { action() }
    }

    private fun resend() {
        if (canInteract()) session?.resend(liveScans, store, LocaleHelper.getSavedLanguage(this))
    }

    private fun openPhotoScan() {
        if (!canInteract()) return
        startActivity(
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                .putExtra(MainActivity.EXTRA_OPEN_SCANNER, true),
        )
        close(false)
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
        binding.stickyHeader.isVisible = (verdict() != null || selected >= 0) && page.root.scrollY > card.root.bottom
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
        val next = listOf(index, row.answer, row.certain, row.waiting, row.reason)
        if (next != shownLeaf) {
            shownLeaf = next
            images.leaf(result.photos[index], result.leaves[index].box, row)
            showSides(result.sides.getOrNull(index).orEmpty())
            content.leaf(binding.leafPage, row)
            bindAppearance(binding.leafPage, row.answer)
        }
        content.species(binding.leafPage, acceptedSpecies(), null)
        bindViewer()
        if (opened) binding.leafPage.root.scrollTo(0, 0)
        showChrome()
    }

    /** The leaf from its other sides, below the photo its answer is about. */
    private fun showSides(photos: List<LivePhoto>) {
        val strip = binding.leafPage.sidePhotos
        strip.removeAllViews()
        strip.isVisible = photos.isNotEmpty()
        for (photo in photos) {
            val view = LiveResultWaitingPhotoBinding.inflate(layoutInflater, strip, false).root
            strip.addView(view)
            images.side(view, photo)
        }
    }

    private fun showSaveState(live: LiveResultSession, state: SaveState) {
        when (state) {
            SaveState.NONE -> Unit
            SaveState.SAVED -> {
                markSaved(live.savedAt)
                showChrome()
            }
            SaveState.FAILED -> if (!live.saveErrorShown) {
                live.saveErrorShown = true
                toast(R.string.live_scan_save_error)
            }
        }
    }

    /** Repeated by whichever comes last, the verdict or the saved row. */
    private fun markSaved(timestamp: Long) {
        savedAt = timestamp
        if (verdict() == null) return
        val summary = binding.plantPage.status.summary
        summary.text = getString(R.string.live_scan_saved_line, ImageUtils.formatRelativeTime(this, timestamp))
        summary.isVisible = true
        bindViewer()
        data?.let { garden.show(it, saved = true) }
    }

    /** The full-screen viewer reads files, so the photos open once the scan is saved. */
    private fun bindViewer() {
        if (savedAt == null || data?.rows.isNullOrEmpty()) return
        for (page in listOf(binding.plantPage, binding.leafPage)) {
            page.photoCard.contentDescription = getString(R.string.result_photo_open_cd)
            page.photoCard.setOnClickListener { openPhotos(page) }
        }
        binding.leafPage.sidePhotos.children.forEachIndexed { side, view ->
            view.setOnClickListener { openPhotos(binding.leafPage, side + 1) }
        }
    }

    /** The wide photo and all leaves, each with its other sides. [side] counts from the photo of the answer. */
    private fun openPhotos(page: LiveResultPageBinding, side: Int = 0) {
        val index = selected
        val leaves = data?.leaves.orEmpty().mapIndexed { leaf, saved ->
            listOf(store.leafPhoto(passId, leaf)) + List(saved.sides) { store.sidePhoto(passId, leaf, it) }
        }
        lifecycleScope.launch {
            val files = withContext(Dispatchers.IO) {
                (listOf(store.overviewPhoto(passId)) + leaves.flatten()).filter { it.isFile }
            }
            val start = if (index < 0) 0 else files.indexOf(leaves[index].getOrNull(side))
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
        if (!canInteract() || sharing?.isActive == true) return
        val text = data?.takeIf { it.complete }?.let { content.shareText(it, species) }
        sharing = lifecycleScope.launch {
            val report = if (askRole().seesLiveReport()) reportSource() else null
            when {
                !canInteract() || checkRunning() -> Unit
                report != null -> shareLiveReport(report, text) { canInteract() && !checkRunning() }.join()
                text != null -> shareLiveText(text)
            }
        }
    }

    /** The role known to this page, or one more short try for an answer that is late or got lost. */
    private suspend fun askRole(): StaffMe? {
        if (role == null) {
            val account = auth.state.value
            val answer = withTimeoutOrNull(ROLE_WAIT_MS) { forum.staffMe().getOrNull() }
            if (role == null && auth.state.value == account) role = answer
        }
        return role
    }

    /** Null for the scans saved by the first builds. */
    private suspend fun reportSource(): (() -> ByteArray)? {
        session?.let { live ->
            val report = live.review.report
            return { report.toJson().encodeToByteArray() }
        }
        val file = store.reportFile(passId)
        return if (withContext(Dispatchers.IO) { file.isFile }) file::readBytes else null
    }

    private fun toast(message: Int) = Toast.makeText(this, message, Toast.LENGTH_SHORT).show()

    private fun showLimit() {
        val live = session ?: return
        if (!canInteract() || dialog?.isShowing == true || live.limitShown) return
        val error = live.denial ?: return
        // The guest is back with an account, so the page offers to send the photos again.
        if (error.refusedAGuest() && signedIn()) return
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
        when {
            isFinishing -> session?.let(LiveSessionHolder::close)
            !isChangingConfigurations -> session?.let(LiveSessionHolder::leave)
        }
        super.onDestroy()
    }

    companion object {
        private const val PASS_ID = "live_pass"
        private const val LEAF_INDEX = "selected_leaf"
        private const val APPEARANCE_TAG = "disease_appearance"
        private const val WAITING_COLUMNS = 4
        private const val ROLE_WAIT_MS = 2_000L

        /** Opens the pass in memory, or the saved scan with this id. [plantId] only from a plant's page. */
        internal fun intent(context: Context, passId: String, plantId: Long? = null): Intent =
            Intent(context, LiveResultActivity::class.java).putExtra(PASS_ID, passId).apply {
                plantId?.let { putExtra(LiveScanActivity.EXTRA_PLANT_ID, it) }
            }
    }
}
