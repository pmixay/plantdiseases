package com.plantdiseases.app.ui.garden

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.StringRes
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.doOnNextLayout
import androidx.core.view.updatePadding
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import com.google.android.material.appbar.MaterialToolbar
import com.google.android.material.tabs.TabLayout
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.billing.EntitlementRepository
import com.plantdiseases.app.billing.ProFeature
import com.plantdiseases.app.billing.ProUi
import com.plantdiseases.app.data.local.PlantEntity
import com.plantdiseases.app.data.local.PlantJournalEntity
import com.plantdiseases.app.data.local.ScanEntity
import com.plantdiseases.app.data.repository.CareRepository
import com.plantdiseases.app.data.repository.ForumRepository
import com.plantdiseases.app.data.repository.LiveScanHistoryItem
import com.plantdiseases.app.data.repository.LiveScanStore
import com.plantdiseases.app.data.repository.PlantRepository
import com.plantdiseases.app.data.repository.RoomRepository
import com.plantdiseases.app.data.repository.AssistantRepository
import com.plantdiseases.app.data.repository.ScanRepository
import com.plantdiseases.app.databinding.ActivityPlantDetailBinding
import com.plantdiseases.app.ui.garden.detail.DetailExtraCardsController
import com.plantdiseases.app.ui.garden.detail.DetailHeaderController
import com.plantdiseases.app.ui.garden.detail.DetailJournalController
import com.plantdiseases.app.ui.garden.detail.DetailPhotosController
import com.plantdiseases.app.ui.garden.detail.DetailTimelineController
import com.plantdiseases.app.ui.garden.detail.dp
import com.plantdiseases.app.ui.live.LiveScanActivity
import com.plantdiseases.app.ui.live.LiveScanGate
import com.plantdiseases.app.ui.onboarding.guidance.OnboardingAnchorKey
import com.plantdiseases.app.ui.onboarding.guidance.OnboardingContext
import com.plantdiseases.app.ui.onboarding.guidance.OnboardingCoordinator
import com.plantdiseases.app.ui.pro.ProActivity
import com.plantdiseases.app.ui.widget.LunarCalendarView
import com.plantdiseases.app.util.ConnectivityObserver
import com.plantdiseases.app.util.Haptics
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.ui.onboarding.guidance.OnboardingStateStore
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import dagger.hilt.android.AndroidEntryPoint
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.YearMonth
import javax.inject.Inject

/**
 * Thin host for the plant-detail screen. It owns the screen chrome (insets,
 * toolbar, edge-to-edge, scroll restore), loads the plant + its scans /
 * journal, and orchestrates the programmatically-built content by delegating
 * each section to a controller in [com.plantdiseases.app.ui.garden.detail]:
 * header/actions, the "extra cards" stack, and the Timeline / Photos / Journal
 * sections. The cover photo launcher must
 * be registered before the activity is STARTED.
 */
@AndroidEntryPoint
class PlantDetailActivity : AppCompatActivity() {

    private lateinit var binding: ActivityPlantDetailBinding
    private lateinit var content: LinearLayout
    private lateinit var overviewContainer: LinearLayout
    private lateinit var careContainer: LinearLayout
    private lateinit var lunarContainer: LinearLayout
    private lateinit var galleryContainer: LinearLayout
    private lateinit var timelineContainer: LinearLayout
    private lateinit var photosContainer: LinearLayout
    private lateinit var journalContainer: LinearLayout
    private lateinit var tabLayout: TabLayout
    private lateinit var toolbar: MaterialToolbar
    private lateinit var toolbarTitle: TextView
    private var plantId: Long = -1L
    private var currentPlant: PlantEntity? = null

    // UI state restored after rotation / process-death (the plant itself
    // reloads from the repository by plantId).
    private var restoredTabIndex = 0
    private var restoredScrollY = 0
    private var lunarNavigationState: LunarCalendarView.NavigationState? = null
    private var lunarCalendarView: LunarCalendarView? = null
    private var loadJob: Job? = null
    private var scrollRestorePosted = false

    private var wateringSuggestion: PlantRepository.WateringSuggestion? = null
    private var lastWateredAt: Long? = null

    @Inject
    lateinit var plantRepository: PlantRepository

    @Inject
    lateinit var roomRepository: RoomRepository

    @Inject
    lateinit var scanRepository: ScanRepository

    @Inject
    lateinit var assistantRepository: AssistantRepository

    @Inject
    lateinit var careRepository: CareRepository

    @Inject
    lateinit var liveScans: LiveScanStore

    @Inject
    lateinit var forumRepository: ForumRepository

    @Inject
    lateinit var authRepository: AuthRepository

    @Inject
    lateinit var connectivity: ConnectivityObserver

    @Inject
    lateinit var onboardingState: OnboardingStateStore

    @Inject
    lateinit var entitlementRepository: EntitlementRepository

    private lateinit var onboardingCoordinator: OnboardingCoordinator
    private val liveScanGate = LiveScanGate()

    /** One view for the whole life of the page, so that a reload does not blink it away. */
    private val liveScanButton: View by lazy {
        layoutInflater.inflate(R.layout.plant_live_scan_button, content, false).apply {
            setOnClickListener {
                startActivity(LiveScanActivity.intent(this@PlantDetailActivity, plantId))
            }
        }
    }

    private val header by lazy {
        DetailHeaderController(
            activity = this,
            plantRepository = plantRepository,
            onReload = ::loadPlant,
            onChooseCover = ::chooseCover,
            onRequestNewScan = ::requestNewScan,
            onOpenHero = { plant, scans -> photos.openHeroPhotoViewer(plant, scans) },
        )
    }
    private val extraCards by lazy {
        DetailExtraCardsController(
            activity = this,
            plantRepository = plantRepository,
            scanRepository = scanRepository,
            assistant = assistantRepository,
            careRepository = careRepository,
            content = content,
            onReload = ::loadPlant,
            onClearWateringSuggestion = { wateringSuggestion = null },
        )
    }
    private val timeline by lazy { DetailTimelineController(this, plantRepository) }
    private val photos by lazy { DetailPhotosController(this) }
    private val journal by lazy { DetailJournalController(this, plantRepository, ::loadPlant) }

    /** Cover-photo picker — the picked URI is persisted on
     *  [PlantEntity.coverPhotoUri] so the garden card thumbnail and
     *  detail-hero render against the user's chosen photo instead of
     *  the most-recent scan. Tapping Clear cover removes it again. */
    private val pickCover = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri != null && tryPersistRead(uri)) {
            lifecycleScope.launch {
                plantRepository.updateCoverPhoto(plantId, uri.toString())
                Toast.makeText(
                    this@PlantDetailActivity,
                    R.string.cover_photo_updated,
                    Toast.LENGTH_SHORT,
                ).show()
                loadPlant()
            }
        }
    }

    /** ``takePersistableUriPermission`` throws SecurityException on
     *  picker URIs whose content provider didn't actually grant the
     *  persistable flag — most system pickers do, some third-party
     *  file providers don't. Without this guard the picker callback
     *  silently crashed and the user saw nothing happen after picking
     *  a photo. Returns true when the URI is now safe to persist;
     *  false ⇒ caller should bail out of the flow. */
    private fun tryPersistRead(uri: Uri): Boolean = try {
        contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        true
    } catch (_: SecurityException) {
        // Do not log the URI: document-provider paths can contain user data.
        android.util.Log.w("PlantDetail", "Persistable URI grant refused")
        Toast.makeText(this, R.string.photo_picker_permission_refused, Toast.LENGTH_SHORT).show()
        false
    }

    private fun requestNewScan() {
        val plant = currentPlant ?: return
        startActivity(PlantScanActivity.intent(this, plant))
    }

    /** As on the camera screen: checked on every return, and dropped with the account that was checked. */
    private fun watchLiveScanAccess() {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                combine(authRepository.state, connectivity.isOnline) { state, online ->
                    if (online) (state as? AuthState.Authenticated)?.session?.sessionId else null
                }.distinctUntilChanged().collectLatest { session ->
                    liveScanGate.refresh(liveScanButton, session, forumRepository::staffMe)
                }
            }
        }
    }

    private fun chooseCover() {
        val plant = currentPlant ?: return
        if (plant.coverPhotoUri == null) {
            pickCover.launch(arrayOf("image/*"))
            return
        }
        MaterialAlertDialogBuilder(this)
            .setItems(arrayOf(getString(R.string.cover_photo_set), getString(R.string.cover_photo_clear))) { _, choice ->
                if (choice == 0) {
                    pickCover.launch(arrayOf("image/*"))
                } else {
                    lifecycleScope.launch {
                        plantRepository.updateCoverPhoto(plant.id, null)
                        loadPlant()
                    }
                }
            }
            .setNegativeButton(R.string.cancel, null)
            .show()
    }

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        plantId = intent.getLongExtra(EXTRA_PLANT_ID, -1L)
        if (plantId == -1L) {
            finish()
            return
        }
        restoredTabIndex = savedInstanceState?.getInt(KEY_TAB, 0) ?: 0
        restoredScrollY = savedInstanceState?.getInt(KEY_SCROLL, 0) ?: 0
        lunarNavigationState = savedInstanceState?.let(::readLunarNavigationState)
        buildLayout()
        onboardingCoordinator = OnboardingCoordinator(this, onboardingState)
        watchLiveScanAccess()
        loadPlant()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        if (::tabLayout.isInitialized) {
            outState.putInt(KEY_TAB, tabLayout.selectedTabPosition.coerceAtLeast(0))
        }
        if (::binding.isInitialized) {
            // If the repository-backed content has not rendered yet, the
            // ScrollView is still empty and reports 0. Preserve the original
            // target through another recreation instead of overwriting it.
            outState.putInt(
                KEY_SCROLL,
                restoredScrollY.takeIf { it > 0 } ?: binding.detailScroll.scrollY,
            )
        }
        (lunarCalendarView?.navigationState() ?: lunarNavigationState)?.let { state ->
            outState.putInt(KEY_LUNAR_YEAR, state.shownMonth.year)
            outState.putInt(KEY_LUNAR_MONTH, state.shownMonth.monthValue)
            outState.putLong(KEY_LUNAR_SELECTED_DAY, state.selectedDate.toEpochDay())
        }
    }

    override fun onRestart() {
        super.onRestart()
        // Coming back from another activity (Light Meter, a scan result,
        // the photo viewer…) — re-read the plant so this screen reflects
        // whatever just changed elsewhere (e.g. the lux reading the Light
        // Meter persisted in ITS onPause, or a freshly attached scan).
        // onRestart (not onResume) so the initial onCreate→loadPlant()
        // isn't doubled on first show.
        loadPlant()
    }

    override fun onResume() {
        super.onResume()
        entitlementRepository.refreshInBackground()
    }

    private fun buildLayout() {
        // Edge-to-edge: let the gradient app bar fill the status-bar area.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        binding = ActivityPlantDetailBinding.inflate(layoutInflater)
        setContentView(binding.root)
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                entitlementRepository.state.collect { state ->
                    lunarCalendarView?.setProAccess(
                        ProUi.allows(state, ProFeature.LUNAR_FULL_CALENDAR),
                    ) { startActivity(ProActivity.intent(this@PlantDetailActivity)) }
                }
            }
        }

        content = binding.detailContent
        toolbar = binding.detailToolbar
        toolbarTitle = binding.detailToolbarTitle

        // Extend the gradient app bar behind the status bar, and keep the
        // scrollable content clear of the navigation bar at the bottom.
        binding.detailScroll.clipToPadding = false
        ViewCompat.setOnApplyWindowInsetsListener(binding.detailAppBar) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            view.setPadding(0, bars.top, 0, 0)
            binding.detailScroll.updatePadding(bottom = bars.bottom)
            insets
        }

        toolbar.apply {
            setContentInsetStartWithNavigation(0)
            setContentInsetsAbsolute(0, 0)
            setContentInsetsRelative(0, 0)
            setPadding(16.dp(this@PlantDetailActivity), 0, 16.dp(this@PlantDetailActivity), 0)
            setNavigationIconTint(getColor(R.color.toolbar_title))
            setNavigationOnClickListener { finish() }
        }
        binding.openDoctor.setOnClickListener {
            currentPlant?.let { DoctorChatSheet.show(supportFragmentManager, it) }
        }
        binding.deletePlant.setOnClickListener { header.confirmDeletePlant() }
    }

    private fun loadPlant() {
        loadJob?.cancel()
        loadJob = lifecycleScope.launch {
            val plant = plantRepository.getPlant(plantId)
            if (plant == null) {
                // Reachable from a notification-centre row up to 30 days after
                // the plant was deleted — a bare finish() just flashes an empty
                // toolbar, so say what happened.
                Toast.makeText(
                    this@PlantDetailActivity,
                    R.string.plant_no_longer_available,
                    Toast.LENGTH_SHORT,
                ).show()
                finish()
                return@launch
            }
            currentPlant = plant
            val scans = plantRepository.getScansForPlant(plantId)
            val journalEntries = plantRepository.getJournalEntries(plantId)
            wateringSuggestion = plantRepository.adaptiveWateringSuggestion(plantId)
            lastWateredAt = plantRepository.lastReminderDoneAt(plantId, "watering")
            render(plant, scans, liveScans.forPlant(plantId), journalEntries)
            restoreScrollAfterContentRender()
        }
    }

    /**
     * The old onCreate `ScrollView.post` ran while the repository load was
     * still suspended and the content container was empty, so rotation always
     * snapped back to the top. Post only after render has rebuilt the complete
     * tab hierarchy, then consume the saved target exactly once.
     */
    private fun restoreScrollAfterContentRender() {
        val target = restoredScrollY
        if (target <= 0 || scrollRestorePosted) return
        scrollRestorePosted = true
        binding.detailScroll.doOnNextLayout {
            binding.detailScroll.scrollTo(0, target)
            restoredScrollY = 0
            scrollRestorePosted = false
        }
    }

    /** Overview holds health, the scan timeline and the journal. The lunar calendar has its own tab. */
    private suspend fun render(
        plant: PlantEntity,
        scans: List<ScanEntity>,
        liveScans: List<LiveScanHistoryItem>,
        journalEntries: List<PlantJournalEntity>,
    ) {
        // Defensive second boundary: repository reads are already filtered,
        // but a retained/legacy list must never feed a raw rejected argmax into
        // the plant header, health, timeline, photos, guide or care surfaces.
        val acceptedScans = scans.filterNot(plantRepository::isAbstainedScan)
        if (::tabLayout.isInitialized) {
            restoredTabIndex = tabLayout.selectedTabPosition.coerceAtLeast(0)
        }
        header.bind(plantId, plant)
        extraCards.bindPlantId(plantId)

        val activePlan = careRepository.activePlan(plant.id)
        val health = plantRepository.getPlantHealth(plant.id, acceptedScans, activePlan?.plan)

        val roomName = plant.roomId?.let { roomRepository.getRoom(it)?.name }
        lunarNavigationState = lunarCalendarView?.navigationState() ?: lunarNavigationState
        content.removeAllViews()
        toolbarTitle.text = plant.name
        val summaryAnchor = header.buildHeader(plant, acceptedScans, journalEntries, health, roomName)
        val actionsAnchor = header.buildActionRow()
        content.addView(summaryAnchor)
        content.addView(actionsAnchor)
        content.addView(liveScanButton)

        val tabsAnchor = header.buildTabs(
            parent = content,
            overviewContainer = { overviewContainer },
            careContainer = { careContainer },
            lunarContainer = { lunarContainer },
            galleryContainer = { galleryContainer },
        ).also { tabLayout = it }
        content.addView(tabsAnchor)

        overviewContainer = tabContainer()
        careContainer = tabContainer().apply { visibility = View.GONE }
        lunarContainer = tabContainer().apply { visibility = View.GONE }
        galleryContainer = tabContainer().apply { visibility = View.GONE }
        content.addView(overviewContainer)
        content.addView(careContainer)
        content.addView(lunarContainer)
        content.addView(galleryContainer)
        applyRestoredTabSelection()

        // ── Overview ──────────────────────────────────────────────────
        overviewContainer.addView(extraCards.buildHealthCard(health))
        extraCards.buildTreatmentPlanCard(plant)?.let { overviewContainer.addView(it) }
        overviewContainer.addView(buildAddObservationEntry())
        extraCards.buildProgressionCard(acceptedScans, currentPlant)?.let { overviewContainer.addView(it) }
        extraCards.buildGuideLink(acceptedScans)?.let { overviewContainer.addView(it) }
        lunarContainer.addView(sectionLabel(R.string.lunar_title))
        lunarContainer.addView(
            LunarCalendarView(this).apply {
                setSpecies(plant.scientificName, plant.commonName ?: plant.species)
                setProAccess(entitlementRepository.allows(ProFeature.LUNAR_FULL_CALENDAR)) {
                    startActivity(ProActivity.intent(this@PlantDetailActivity))
                }
                lunarNavigationState?.let { state -> restoreNavigationState(state) }
                onRequestScrollTo = { target ->
                    val rect = android.graphics.Rect()
                    target.getDrawingRect(rect)
                    binding.detailScroll.offsetDescendantRectToMyCoords(target, rect)
                    binding.detailScroll.smoothScrollTo(0, rect.top)
                }
            }.also { lunarCalendarView = it },
        )

        // ── Care ──────────────────────────────────────────────────────
        val careAnchor = extraCards.buildCarePlanSlot(plant, acceptedScans)
        careContainer.addView(careAnchor)
        extraCards.buildLastWateredStrip(lastWateredAt)?.let { careContainer.addView(it) }
        extraCards.buildAdaptiveWateringChip(wateringSuggestion, currentPlant)?.let { careContainer.addView(it) }
        careContainer.addView(extraCards.buildLightMeterEntry(plant))
        careContainer.addView(extraCards.buildWaterCalculatorEntry(plant))
        val assistantAnchor = binding.openDoctor

        // ── History — Timeline then Journal, both visible together ──────
        timelineContainer = tabContainer()
        overviewContainer.addView(sectionLabel(R.string.timeline))
        overviewContainer.addView(timelineContainer)
        journalContainer = tabContainer()
        overviewContainer.addView(sectionLabel(R.string.plant_journal))
        overviewContainer.addView(journalContainer)
        timeline.renderTimeline(timelineContainer, plantId, acceptedScans, liveScans)
        journal.renderJournal(journalContainer, plantId, journalEntries)

        // ── Gallery ───────────────────────────────────────────────────
        photosContainer = tabContainer()
        galleryContainer.addView(photosContainer)
        photos.renderPhotos(photosContainer, acceptedScans, journalEntries)

        onboardingCoordinator.registerAnchor(OnboardingAnchorKey.GARDEN_PLANT_SUMMARY, summaryAnchor)
        onboardingCoordinator.registerAnchor(OnboardingAnchorKey.GARDEN_PLANT_ACTIONS, actionsAnchor)
        onboardingCoordinator.registerAnchor(OnboardingAnchorKey.GARDEN_PLANT_CARE, careAnchor)
        onboardingCoordinator.registerAnchor(OnboardingAnchorKey.GARDEN_PLANT_HISTORY, tabsAnchor)
        onboardingCoordinator.registerAnchor(
            OnboardingAnchorKey.GARDEN_PLANT_ASSISTANT,
            assistantAnchor,
            pauseAfterTarget = true,
        )
        onboardingCoordinator.setContext(OnboardingContext.GARDEN_PLANT_DETAILS)
    }

    private fun sectionLabel(@StringRes textRes: Int): View = TextView(this).apply {
        text = getString(textRes).uppercase()
        textSize = 12f
        letterSpacing = 0.06f
        setTextColor(getColor(R.color.on_surface))
        typeface = android.graphics.Typeface.create("sans-serif-medium", android.graphics.Typeface.NORMAL)
        layoutParams = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = 16.dp(this@PlantDetailActivity) }
    }

    private fun tabContainer(): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        layoutParams = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = 14.dp(this@PlantDetailActivity) }
    }

    private fun buildAddObservationEntry(): View = TextView(this).apply {
        text = getString(R.string.add_observation)
        textSize = 13f
        setTextColor(getColor(R.color.primary))
        typeface = android.graphics.Typeface.create("sans-serif-medium", android.graphics.Typeface.NORMAL)
        setPadding(4.dp(this@PlantDetailActivity), 10.dp(this@PlantDetailActivity), 4.dp(this@PlantDetailActivity), 4.dp(this@PlantDetailActivity))
        isClickable = true
        isFocusable = true
        setOnClickListener {
            Haptics.tick(this@PlantDetailActivity)
            header.showNoteDialog()
        }
    }

    private fun applyRestoredTabSelection() {
        if (restoredTabIndex in 0 until tabLayout.tabCount) {
            tabLayout.getTabAt(restoredTabIndex)?.select()
        }
    }

    private fun readLunarNavigationState(bundle: Bundle): LunarCalendarView.NavigationState? {
        if (!bundle.containsKey(KEY_LUNAR_YEAR) || !bundle.containsKey(KEY_LUNAR_SELECTED_DAY)) return null
        return runCatching {
            LunarCalendarView.NavigationState(
                shownMonth = YearMonth.of(
                    bundle.getInt(KEY_LUNAR_YEAR),
                    bundle.getInt(KEY_LUNAR_MONTH),
                ),
                selectedDate = LocalDate.ofEpochDay(bundle.getLong(KEY_LUNAR_SELECTED_DAY)),
            )
        }.getOrNull()
    }

    companion object {
        const val EXTRA_PLANT_ID = "extra_plant_id"

        private const val KEY_TAB = "plant_detail_tab"
        private const val KEY_SCROLL = "plant_detail_scroll"
        private const val KEY_LUNAR_YEAR = "plant_detail_lunar_year"
        private const val KEY_LUNAR_MONTH = "plant_detail_lunar_month"
        private const val KEY_LUNAR_SELECTED_DAY = "plant_detail_lunar_selected_day"
    }
}
