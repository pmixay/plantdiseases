package com.plantdiseases.app.ui.result

import android.animation.ValueAnimator
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.util.TypedValue
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.ViewGroup
import android.view.animation.DecelerateInterpolator
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.updatePadding
import androidx.lifecycle.lifecycleScope
import com.bumptech.glide.Glide
import com.bumptech.glide.load.resource.bitmap.CenterCrop
import com.bumptech.glide.load.resource.bitmap.RoundedCorners
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.plantdiseases.app.MainActivity
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.data.GuideDataProvider
import com.plantdiseases.app.data.local.ScanEntity
import com.plantdiseases.app.data.repository.CareRepository
import com.plantdiseases.app.data.repository.PlantRepository
import com.plantdiseases.app.data.repository.AssistantRepository
import com.plantdiseases.app.data.repository.CommunityScanRepository
import com.plantdiseases.app.data.repository.FeedbackRepository
import com.plantdiseases.app.data.repository.ScanRepository
import com.plantdiseases.app.databinding.ActivityResultBinding
import com.plantdiseases.app.ui.analysis.AnalysisActivity
import com.plantdiseases.app.ui.account.QuickSignIn
import com.plantdiseases.app.ui.community.CommunityJoin
import com.plantdiseases.app.ui.onboarding.guidance.OnboardingAnchorKey
import com.plantdiseases.app.ui.onboarding.guidance.OnboardingContext
import com.plantdiseases.app.ui.onboarding.guidance.OnboardingCoordinator
import com.plantdiseases.app.ui.onboarding.guidance.OnboardingStateStore
import com.plantdiseases.app.util.ConnectivityObserver
import com.plantdiseases.app.util.Haptics
import com.plantdiseases.app.util.ImageUtils
import com.plantdiseases.app.util.InAppReviewManager
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.ModelFamily
import com.plantdiseases.app.util.ModelFamilyPrefs
import com.plantdiseases.app.util.ModelSelector
import com.plantdiseases.app.util.PrivacyConsentPrefs
import com.plantdiseases.app.util.enableWhileOnline
import dagger.hilt.android.AndroidEntryPoint
import kotlinx.coroutines.launch
import java.io.File
import javax.inject.Inject

/**
 * Shows one saved scan's diagnosis. The activity is a thin host: it owns the
 * screen chrome (insets, toolbar, pinch-zoom, sticky header, skeleton) and the
 * status/image header, then hands each independent section to a controller —
 * [DiagnosisContentController], [CommunityController],
 * [CarePlanController], [FeedbackController], [GardenAttachController] and
 * [ShareController]. The activity-result permission launchers stay here because
 * they must be registered before the activity is STARTED.
 */
@AndroidEntryPoint
class ResultActivity : AppCompatActivity() {

    private enum class ConfidenceAdvisory {
        LOW,
        VERY_LOW,
    }

    private lateinit var binding: ActivityResultBinding

    @Inject
    lateinit var scanRepository: ScanRepository

    @Inject
    lateinit var assistantRepository: AssistantRepository

    @Inject
    lateinit var feedbackRepository: FeedbackRepository

    @Inject
    lateinit var communityScanRepository: CommunityScanRepository

    @Inject
    lateinit var onboardingState: OnboardingStateStore

    @Inject
    lateinit var connectivity: ConnectivityObserver

    @Inject
    lateinit var plantRepository: PlantRepository

    @Inject
    lateinit var careRepository: CareRepository

    @Inject
    lateinit var authRepository: AuthRepository

    @Inject
    lateinit var privacyConsentPrefs: PrivacyConsentPrefs

    private var scaleFactor = 1.0f
    private lateinit var scaleGestureDetector: ScaleGestureDetector
    private var skeletonAnimator: ValueAnimator? = null
    private lateinit var onboardingCoordinator: OnboardingCoordinator

    private var pendingScanForToolbar: ScanEntity? = null

    /** One capability refresh per screen, however often the result re-binds. */
    private var frontierCapabilityRequested = false

    /** True for the one render that follows a just-completed analysis; see
     *  [EXTRA_FRESH_SCAN]. Cleared as soon as it is spent. */
    private var freshScan = false

    // RuStore in-app review prompt, shared by every "the user just had a good
    // moment" controller below — one cooldown across all of them (see
    // InAppReviewManager), not one per call site.
    private val reviewManager by lazy { InAppReviewManager(this) }

    private val diagnosisContent by lazy { DiagnosisContentController(this, binding, plantRepository) }
    private val carePlan by lazy {
        CarePlanController(this, binding, assistantRepository, plantRepository, reviewManager)
    }
    private val feedback by lazy {
        FeedbackController(
            this,
            binding,
            scanRepository,
            feedbackRepository,
            privacyConsentPrefs,
            reviewManager,
        )
    }
    private val gardenAttach by lazy {
        GardenAttachController(
            this,
            binding,
            plantRepository,
            scanRepository,
            assistantRepository,
            careRepository,
            reviewManager,
        )
    }
    private val share by lazy { ShareController(this, scanRepository) }

    // Both register result launchers, so they are built with the activity.
    private val communityJoin = CommunityJoin(this)
    private val quickSignIn = QuickSignIn.of(this)
    private val community by lazy {
        CommunityController(
            this,
            binding,
            scanRepository,
            communityScanRepository,
            authRepository,
            connectivity,
            communityJoin,
            quickSignIn,
        )
    }

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Only a scan that JUST finished analysing earns the success buzz.
        // Opening a saved scan from the gallery or a plant's timeline was
        // buzzing too, which read as "we scanned something" when nothing had
        // happened. `savedInstanceState == null` keeps a rotation from
        // re-firing it on the same scan.
        freshScan = savedInstanceState == null &&
            intent.getBooleanExtra(EXTRA_FRESH_SCAN, false)
        // Edge-to-edge: let the gradient app bar fill the status-bar area.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        binding = ActivityResultBinding.inflate(layoutInflater)
        setContentView(binding.root)
        onboardingCoordinator = OnboardingCoordinator(
            host = this,
            store = onboardingState,
            navigateToContext = { target ->
                if (target == OnboardingContext.CAMERA || target == OnboardingContext.HOME) {
                    finish()
                    true
                } else {
                    false
                }
            },
        )
        onboardingCoordinator.setContext(OnboardingContext.RESULT)

        ViewCompat.setOnApplyWindowInsetsListener(binding.appBar) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            view.updatePadding(top = bars.top)
            // Lift the bottom action bar above the gesture / nav bar. It's a
            // MaterialCardView whose setPadding() is a no-op (CardView manages
            // its own padding), so setContentPadding() is the inset it honours;
            // the frosted-glass background still fills down behind the bar.
            binding.bottomActionBar.setContentPadding(0, 0, 0, bars.bottom)
            insets
        }

        // Keep the scroll content clear of the floating bottom bar. The bar's
        // height isn't known until layout — a static paddingBottom left the
        // last card hidden behind the buttons — so match it to the measured
        // height instead.
        binding.bottomActionBar.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            val h = binding.bottomActionBar.height
            if (h > 0 && binding.scrollView.paddingBottom != h) {
                binding.scrollView.updatePadding(bottom = h)
            }
        }

        val scanId = intent.getLongExtra(EXTRA_SCAN_ID, -1)
        if (scanId == -1L) {
            finish()
            return
        }

        binding.toolbar.setNavigationOnClickListener { finish() }
        setupToolbarMenu()
        setupPinchToZoom()
        setupStickyHeader()
        // The diagnosis itself is already saved locally and reads fine offline,
        // so there is no strip on this screen. Only the follow-ups that need
        // the server are held back: the AI doctor and re-running an offline
        // scan online. (Whether they are shown at all is decided per-verdict in
        // displayResult; this only decides whether a shown one can be used
        // right now.) The "Ask the community" button is deliberately absent:
        // CommunityController owns its enabled state outright.
        enableWhileOnline(
            connectivity.isOnline,
            binding.btnAskDoctor,
            binding.btnImproveOnline,
        )
        // Registered in onCreate so the handoffs survive the activity + sheet
        // being recreated together (rotation, process death with a sheet open).
        feedback.registerCorrectionListener(scanId) { pendingScanForToolbar }
        gardenAttach.registerCreatePlantListener()
        loadResult(scanId)
    }

    private fun setupToolbarMenu() {
        binding.toolbar.inflateMenu(R.menu.result_toolbar_menu)
        binding.toolbar.setOnMenuItemClickListener { item ->
            val scan = pendingScanForToolbar ?: return@setOnMenuItemClickListener false
            when (item.itemId) {
                R.id.action_delete -> {
                    onDeleteAction(scan)
                    true
                }
                else -> false
            }
        }
    }

    private fun onDeleteAction(scan: ScanEntity) {
        MaterialAlertDialogBuilder(this)
            .setTitle(R.string.delete_scan)
            .setMessage(R.string.delete_scan_confirm)
            .setPositiveButton(R.string.delete) { _, _ ->
                lifecycleScope.launch {
                    runCatching { File(scan.imagePath).delete() }
                    scanRepository.deleteScan(scan.id)
                    finish()
                }
            }
            .setNegativeButton(R.string.cancel, null)
            .show()
    }

    private fun setupPinchToZoom() {
        scaleGestureDetector = ScaleGestureDetector(
            this,
            object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
                override fun onScale(detector: ScaleGestureDetector): Boolean {
                    scaleFactor *= detector.scaleFactor
                    scaleFactor = scaleFactor.coerceIn(1.0f, 3.0f)
                    binding.imageFrame.scaleX = scaleFactor
                    binding.imageFrame.scaleY = scaleFactor
                    return true
                }
            }
        )

        binding.cardImage.setOnTouchListener { _, event ->
            scaleGestureDetector.onTouchEvent(event)
            if (event.action == MotionEvent.ACTION_UP && event.pointerCount <= 1) {
                if (scaleFactor > 1.01f) {
                    binding.imageFrame.animate().scaleX(1f).scaleY(1f).setDuration(200).start()
                    scaleFactor = 1.0f
                }
            }
            scaleGestureDetector.isInProgress
        }
    }

    private fun setupStickyHeader() {
        binding.scrollView.setOnScrollChangeListener { _, _, scrollY, _, _ ->
            binding.stickyHeader.visibility =
                if (scrollY > binding.cardStatus.bottom) View.VISIBLE else View.GONE
        }
    }

    private fun loadResult(scanId: Long) {
        binding.skeletonLayout.visibility = View.VISIBLE
        binding.scrollView.visibility = View.GONE
        binding.bottomActionBar.visibility = View.GONE
        animateSkeleton()

        lifecycleScope.launch {
            val scan = scanRepository.getScanById(scanId)
            if (scan == null) {
                finish()
                return@launch
            }

            skeletonAnimator?.cancel()
            binding.skeletonLayout.visibility = View.GONE
            binding.scrollView.visibility = View.VISIBLE
            binding.bottomActionBar.visibility = View.VISIBLE

            displayResult(scan, scanRepository)
            if (freshScan) {
                freshScan = false
                Haptics.success(this@ResultActivity)
            }
            onboardingCoordinator.registerAnchor(
                OnboardingAnchorKey.RESULT_DIAGNOSIS,
                binding.cardStatus,
            )
            onboardingCoordinator.registerAnchor(
                OnboardingAnchorKey.RESULT_ADD_TO_GARDEN,
                binding.btnAddToGarden,
                available = { binding.btnAddToGarden.isShown },
                pauseAfterTarget = true,
            )
        }
    }

    private fun animateSkeleton() {
        skeletonAnimator?.cancel()
        // Walk the first child of the ShimmerFrameLayout (the inner LinearLayout
        // of placeholder cards) so each block still fades independently.
        val container = binding.skeletonLayout.getChildAt(0) as? ViewGroup
            ?: binding.skeletonLayout
        val animator = ValueAnimator.ofFloat(0.3f, 0.7f).apply {
            duration = 800
            repeatMode = ValueAnimator.REVERSE
            repeatCount = ValueAnimator.INFINITE
            addUpdateListener { anim ->
                val alpha = anim.animatedValue as Float
                for (i in 0 until container.childCount) {
                    container.getChildAt(i).alpha = alpha
                }
            }
        }
        skeletonAnimator = animator
        animator.start()
    }

    /** Leaf boxes over the photo, on a disease verdict only. */
    private fun bindLeafBoxes(
        scan: ScanEntity,
        repository: ScanRepository,
        isAbstained: Boolean,
        isHealthyVerdict: Boolean,
    ) = with(binding) {
        // YOLOv8 bbox overlay — only on a disease verdict with regions. The
        // bbox coords are in the server-side image's pixel space (the scan
        // row carries those dims); render against them directly. Stage 1 is
        // a single-class leaf detector and "diseased" is one whole-image
        // verdict, so mark EVERY detected leaf red (not just the primary
        // crop) — the primary box just gets a thicker stroke.
        val regions = repository.parseRegions(scan.regions)
        heatmapOverlay.visibility = if (isAbstained) View.GONE else View.VISIBLE
        if (isAbstained) tvHeatmapLabel.visibility = View.GONE
        if (!isAbstained && !isHealthyVerdict && regions.isNotEmpty()) {
            val primaryIdx = scan.primaryRegionIndex ?: -1
            val overlayBoxes = regions.mapIndexed { i, r ->
                HeatmapOverlayView.Box(
                    x = r.x,
                    y = r.y,
                    width = r.width,
                    height = r.height,
                    diseased = true,
                    primary = i == primaryIdx,
                )
            }
            heatmapOverlay.setBoxes(overlayBoxes, scan.detectionImageWidth, scan.detectionImageHeight)
            heatmapOverlay.postDelayed({
                heatmapOverlay.animateIn()
                tvHeatmapLabel.visibility = View.VISIBLE
                tvHeatmapLabel.alpha = 0f
                tvHeatmapLabel.animate().alpha(1f).setDuration(600).start()
            }, 500)
        }
    }

    /** The confidence line, bar and sticky label; hidden on an abstention. */
    private fun bindConfidence(scan: ScanEntity, isAbstained: Boolean) = with(binding) {
        val confidencePercent = (scan.confidence * 100).toInt()
        // On abstention the raw confidence is diagnostic, not an accepted
        // diagnosis score, so keep it out of the user-facing status card.
        if (isAbstained) {
            tvConfidence.visibility = View.GONE
            progressConfidence.visibility = View.GONE
            tvStickyConfidence.visibility = View.GONE
        } else {
            tvConfidence.visibility = View.VISIBLE
            progressConfidence.visibility = View.VISIBLE
            tvStickyConfidence.visibility = View.VISIBLE
            tvConfidence.text = getString(R.string.confidence_format, confidencePercent)
            tvStickyConfidence.text = getString(R.string.confidence_format, confidencePercent)
            progressConfidence.max = 100
            progressConfidence.progress = 0
            ValueAnimator.ofInt(0, confidencePercent).apply {
                duration = 800
                interpolator = DecelerateInterpolator(2.5f)
                addUpdateListener { anim -> progressConfidence.progress = anim.animatedValue as Int }
            }.start()
        }
    }

    /** The status label and icon; returns the status card's background colour. */
    private fun bindStatusLabel(
        isInconclusive: Boolean,
        isNotAPlant: Boolean,
        isHealthyVerdict: Boolean,
    ): Int = with(binding) {
        when {
            isInconclusive -> {
                tvStatusLabel.text = getString(R.string.status_inconclusive)
                tvStatusLabel.setTextColor(getColor(R.color.neutral_blue))
                ivStatusIcon.setImageResource(R.drawable.ic_warning)
                ivStatusIcon.setColorFilter(getColor(R.color.neutral_blue))
                R.color.neutral_blue_bg
            }
            isNotAPlant -> {
                tvStatusLabel.text = getString(R.string.status_not_a_plant)
                tvStatusLabel.setTextColor(getColor(R.color.neutral_blue))
                ivStatusIcon.setImageResource(R.drawable.ic_warning)
                ivStatusIcon.setColorFilter(getColor(R.color.neutral_blue))
                R.color.neutral_blue_bg
            }
            isHealthyVerdict -> {
                tvStatusLabel.text = getString(R.string.status_healthy)
                tvStatusLabel.setTextColor(getColor(R.color.healthy_green))
                ivStatusIcon.setImageResource(R.drawable.ic_healthy)
                ivStatusIcon.clearColorFilter()
                R.color.healthy_green_bg
            }
            else -> {
                tvStatusLabel.text = getString(R.string.status_disease)
                tvStatusLabel.setTextColor(getColor(R.color.disease_red))
                ivStatusIcon.setImageResource(R.drawable.ic_disease)
                ivStatusIcon.clearColorFilter()
                R.color.disease_red_bg
            }
        }
    }

    private fun bindFeedback(scan: ScanEntity, isAbstained: Boolean, isOfflineAqua: Boolean) = with(binding) {
        // Toxicity renders for accepted plant verdicts only.
        // Feedback binds to a server-issued scan_id; an offline Aqua scan
        // has none, so it's hidden rather than offering an action that
        // can't post. NAP gets a dedicated single-action variant: a
        // wrongly-rejected plant photo is high-value retraining signal,
        // so the card offers a structured "This is a plant" correction
        // instead of the yes/no pair.
        if (isAbstained) {
            if (isOfflineAqua) {
                cardFeedback.visibility = View.GONE
            } else {
                feedback.bindNotAPlant(scan)
            }
        } else {
            if (isOfflineAqua) {
                cardFeedback.visibility = View.GONE
            } else {
                feedback.bind(scan)
            }
        }
    }

    private fun displayResult(scan: ScanEntity, repository: ScanRepository) {
        val isRu = LocaleHelper.isRussian(this)
        val isNotAPlant = repository.isNotAPlantScan(scan)
        val isAbstained = repository.isAbstainedScan(scan)
        val isInconclusive = isAbstained && !isNotAPlant
        val warnings = repository.parseWarnings(scan.warnings)
        // A rejected raw healthy/disease argmax is diagnostic evidence, not a
        // verdict. The repository's shared policy prevents it from driving any
        // disease badge or downstream action.
        val isHealthyVerdict = repository.isHealthyVerdict(scan)
        // On-device (Aqua) scan: local-first and deliberately limited. It has no
        // server-issued scan_id, so it never joins the community feed, can't be
        // added to the garden, and has no feedback channel. The offline warning
        // card (DiagnosisContentController) marks it in the result body.
        val isOfflineAqua = "offline_aqua" in warnings
        val confidenceAdvisory = confidenceAdvisoryFor(scan, warnings, isAbstained)
        val diseaseName = when {
            isInconclusive -> getString(R.string.inconclusive_diagnosis_name)
            isNotAPlant -> getString(R.string.not_a_plant_diagnosis_name)
            isRu -> scan.diseaseNameRu
            else -> scan.diseaseName
        }
        val resultDescription = when {
            isInconclusive -> getString(R.string.inconclusive_result_body)
            isNotAPlant -> getString(R.string.not_a_plant_result_body)
            isRu -> scan.descriptionRu
            else -> scan.description
        }

        binding.apply {
            Glide.with(this@ResultActivity)
                .load(File(scan.imagePath))
                .transform(CenterCrop(), RoundedCorners(24))
                .into(ivPlant)

            bindLeafBoxes(scan, repository, isAbstained, isHealthyVerdict)

            tvDiseaseName.text = diseaseName
            tvStickyName.text = diseaseName
            tvDiseaseName.post { fitDiseaseNameToQuestionButton() }

            // Both the guide and example image move into the compact question
            // overlay, keeping the scrollable result focused on care actions.
            val guideId = GuideDataProvider.guideIdForDisease(repository.verdictClassKey(scan) ?: "")
            // Example/guide content is meaningful only for an accepted class.
            val appearanceImageUrl =
                GuideDataProvider.exampleImageUrlForDisease(repository.verdictClassKey(scan) ?: "")
            btnDiseaseAppearance.visibility = if (isAbstained) View.GONE else View.VISIBLE
            btnDiseaseAppearance.setOnClickListener {
                if (supportFragmentManager.findFragmentByTag(DISEASE_APPEARANCE_TAG) == null) {
                    DiseaseAppearanceDialog.newInstance(
                        imageUrl = appearanceImageUrl,
                        diseaseName = diseaseName,
                        description = resultDescription,
                        guideId = guideId,
                    ).show(supportFragmentManager, DISEASE_APPEARANCE_TAG)
                }
            }

            bindConfidence(scan, isAbstained)

            val statusBackgroundColor = bindStatusLabel(isInconclusive, isNotAPlant, isHealthyVerdict)
            bindInlineConfidenceAdvisory(confidenceAdvisory, statusBackgroundColor)
            bindFrontierRecheck(scan, repository, warnings)

            // Rejections keep only neutral retry/correction content. The raw
            // class/probabilities remain stored for audit but never leak into
            // disease care, species, community, doctor, guide or share UI.
            if (isAbstained) {
                cardDescription.visibility = View.VISIBLE
                tvDescription.text = resultDescription
                cardAlternatives.visibility = View.GONE
                cardSpecies.visibility = View.GONE
                cardSimilarScans.visibility = View.GONE
                cardPipelineWarning.visibility = View.GONE
                btnAskDoctor.visibility = View.GONE
                // Collapse the bottom bar to the retake action.
                btnShare.visibility = View.GONE
                btnAddToGarden.visibility = View.GONE
            } else {
                // Plant descriptions now live in the question-mark overlay
                // alongside their visual example and full guide.
                cardDescription.visibility = View.GONE
                btnShare.visibility = View.VISIBLE
                // Offline Aqua scans can't be added to the garden (limited, local).
                btnAddToGarden.visibility = if (isOfflineAqua) View.GONE else View.VISIBLE
                diagnosisContent.bindPipelineWarnings(scan, repository)
                diagnosisContent.bindAlternatives(scan, repository, isRu)
                binding.cardSpecies.bind(scan.speciesScientific, scan.speciesCommon)
                community.bindSimilarScans(scan, repository, isRu)
                btnAskDoctor.visibility = View.VISIBLE
                diagnosisContent.setupAskDoctor(scan, repository)
                carePlan.bind(scan, repository, isRu)
            }

            bindFeedback(scan, isAbstained, isOfflineAqua)

            tvDate.text = ImageUtils.formatRelativeTime(this@ResultActivity, scan.timestamp)

            btnNewScan.setOnClickListener {
                // Always land back on the scanner tab — finish() alone would
                // return to whichever tab launched the result (e.g. Gallery).
                startActivity(
                    Intent(this@ResultActivity, MainActivity::class.java).apply {
                        addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        putExtra(MainActivity.EXTRA_OPEN_SCANNER, true)
                    },
                )
                finish()
            }

            btnAddToGarden.text = if (scan.plantId == null) {
                getString(R.string.add_to_garden)
            } else {
                getString(R.string.added_to_garden)
            }
            btnAddToGarden.setOnClickListener { gardenAttach.showAddToGardenDialog(scan) }
            btnShare.setOnClickListener { share.share(scan, repository, isRu) }

            // Offline (Aqua) scans can be upgraded: re-run the same photo through
            // the full online model. Shown in the offline warning card only.
            btnImproveOnline.visibility = if (isOfflineAqua) View.VISIBLE else View.GONE
            if (isOfflineAqua) {
                btnImproveOnline.setOnClickListener { improveOnline(scan) }
            }

            // No-photo fallback CTA: offer the symptom checker whenever the
            // pipeline couldn't get a confident plant read or the diagnosis is
            // low-confidence, so the user still gets guidance.
            val showSymptomChecker = isAbstained || (scan.confidence < 0.5f && !isHealthyVerdict)
            btnSymptomChecker.visibility = if (showSymptomChecker) View.VISIBLE else View.GONE
            btnSymptomChecker.setOnClickListener {
                startActivity(
                    Intent(this@ResultActivity, com.plantdiseases.app.ui.symptom.SymptomCheckerActivity::class.java),
                )
            }

            // "Ask the community" posts the user's OWN scan to the forum,
            // offered on every server-diagnosed plant verdict (the owner may
            // doubt any result). Hidden for NAP and for offline scans (no
            // server scan to attach).
            if (!isAbstained && !isOfflineAqua) {
                btnAskCommunity.visibility = View.VISIBLE
                community.setupAskCommunity(scan)
            } else {
                btnAskCommunity.visibility = View.GONE
            }
            // The row only exists to pair the two follow-up actions; it goes
            // with them so no empty gap is left above the care plan.
            resultActionRow.visibility = if (
                btnAskCommunity.visibility == View.VISIBLE ||
                btnAskDoctor.visibility == View.VISIBLE
            ) {
                View.VISIBLE
            } else {
                View.GONE
            }

            animateCardsIn()

            // Toolbar overflow menu owns the delete action.
            pendingScanForToolbar = scan
        }
    }

    /**
     * Treat the server warning as the source of truth, while retaining the
     * old numeric fallbacks for scans saved by older app/server versions.
     * Very low always wins when both flags are present.
     */
    private fun confidenceAdvisoryFor(
        scan: ScanEntity,
        warnings: List<String>,
        isAbstained: Boolean,
    ): ConfidenceAdvisory? {
        if (isAbstained) return null
        return when {
            "very_low_confidence" in warnings || scan.confidence < VERY_LOW_CONFIDENCE_FALLBACK ->
                ConfidenceAdvisory.VERY_LOW
            "low_confidence" in warnings || scan.confidence < LOW_CONFIDENCE_FALLBACK ->
                ConfidenceAdvisory.LOW
            else -> null
        }
    }

    /**
     * Keep the diagnosis label beside the help button on every display width.
     * The server can return long localized names, so reduce only this label
     * until its measured text fits the space left by the fixed-size button.
     */
    private fun fitDiseaseNameToQuestionButton() {
        if (binding.btnDiseaseAppearance.visibility != View.VISIBLE) return

        val textView = binding.tvDiseaseName
        val questionButton = binding.btnDiseaseAppearance
        val marginStart = (questionButton.layoutParams as? ViewGroup.MarginLayoutParams)
            ?.marginStart
            ?: 0
        val availableWidth = (
            binding.diseaseStatusTextColumn.width - questionButton.width - marginStart
            ).coerceAtLeast(1)

        textView.maxWidth = availableWidth
        var textSizeSp = 18f
        textView.setTextSize(TypedValue.COMPLEX_UNIT_SP, textSizeSp)
        while (textSizeSp > 14f && textView.paint.measureText(textView.text.toString()) > availableWidth) {
            textSizeSp -= 0.5f
            textView.setTextSize(TypedValue.COMPLEX_UNIT_SP, textSizeSp)
        }
    }

    /** Keeps uncertainty and its recovery action in the diagnosis card. */
    private fun bindInlineConfidenceAdvisory(
        advisory: ConfidenceAdvisory?,
        standardBackgroundColor: Int,
    ) = binding.run {
        val isVisible = advisory != null
        statusConfidenceGradient.visibility = if (isVisible) View.VISIBLE else View.GONE
        inlineConfidenceNotice.visibility = if (isVisible) View.VISIBLE else View.GONE
        cardStatus.setCardBackgroundColor(
            if (isVisible) Color.TRANSPARENT else getColor(standardBackgroundColor),
        )

        if (advisory != null) {
            tvInlineConfidenceTitle.setText(
                when (advisory) {
                    ConfidenceAdvisory.VERY_LOW -> R.string.warning_very_low_confidence_title
                    ConfidenceAdvisory.LOW -> R.string.warning_low_confidence_title
                },
            )
            tvInlineConfidenceBody.setText(R.string.inline_confidence_retake)
        }
    }

    /**
     * Offer the frontier model on an uncertain server result
     * ([ModelSelector.offersFrontier]). The button is shown whenever it could
     * help and enabled only while the server offers frontier; the cached
     * capability renders at once and a fresh one replaces it when it arrives.
     */
    private fun bindFrontierRecheck(scan: ScanEntity, repository: ScanRepository, warnings: List<String>) {
        val offered = ModelSelector.offersFrontier(
            warnings = warnings,
            abstentionReason = repository.abstentionReason(scan),
            confidence = scan.confidence,
            predictionSetSize = repository.parsePredictionSet(scan.predictionSet).size,
        )
        binding.frontierRecheck.visibility = if (offered) View.VISIBLE else View.GONE
        if (!offered) return
        renderFrontierAvailability(ModelFamilyPrefs.frontierAvailable(this))
        binding.btnFrontierRecheck.setOnClickListener { recheckWithFrontier(scan) }
        if (frontierCapabilityRequested) return
        frontierCapabilityRequested = true
        lifecycleScope.launch {
            scanRepository.fetchCapabilities().onSuccess { caps ->
                val available = caps.families.firstOrNull { it.id == ModelFamily.FRONTIER.id }?.available ?: false
                ModelFamilyPrefs.setFrontierAvailable(this@ResultActivity, available)
                if (!isFinishing && !isDestroyed) renderFrontierAvailability(available)
            }
        }
    }

    private fun renderFrontierAvailability(available: Boolean) {
        binding.btnFrontierRecheck.isEnabled = available
        binding.tvFrontierUnavailable.visibility = if (available) View.GONE else View.VISIBLE
    }

    /** Re-run the photo through the frontier model; its result replaces this
     *  scan in place (the same force-family + replace-scan flow as the online
     *  upgrade below). Metered like any larger-model analysis: the analysis
     *  screen shows the daily-limit dialog if the allowance is used up. */
    private fun recheckWithFrontier(scan: ScanEntity) {
        if (!connectivity.lastKnownOnline) {
            Toast.makeText(this, R.string.frontier_recheck_no_network, Toast.LENGTH_SHORT).show()
            return
        }
        startActivity(
            Intent(this, AnalysisActivity::class.java).apply {
                putExtra(AnalysisActivity.EXTRA_IMAGE_PATH, scan.imagePath)
                putExtra(AnalysisActivity.EXTRA_FORCE_FAMILY, ModelFamily.FRONTIER.id)
                putExtra(AnalysisActivity.EXTRA_REPLACE_SCAN_ID, scan.id)
            },
        )
        finish()
    }

    /** Re-run an offline scan's photo through the full online model. Needs the
     *  server to be reachable; the online result replaces the offline scan in
     *  place (AnalysisActivity's force-family + replace-scan flow).
     *
     *  The check is the app's shared one. This screen used to re-derive it from
     *  NetworkCapabilities on its own, which passed happily on a stale VPN
     *  tunnel — sending the user into an analysis that could only time out. */
    private fun improveOnline(scan: ScanEntity) {
        if (!connectivity.lastKnownOnline) {
            Toast.makeText(this, R.string.improve_online_no_network, Toast.LENGTH_SHORT).show()
            return
        }
        startActivity(
            Intent(this, AnalysisActivity::class.java).apply {
                putExtra(AnalysisActivity.EXTRA_IMAGE_PATH, scan.imagePath)
                putExtra(AnalysisActivity.EXTRA_FORCE_FAMILY, ModelFamily.GAMMA.id)
                putExtra(AnalysisActivity.EXTRA_REPLACE_SCAN_ID, scan.id)
            },
        )
        finish()
    }

    private fun animateCardsIn() {
        val cards = listOf(
            binding.cardStatus,
            binding.cardSpecies,
            binding.cardPipelineWarning,
            binding.resultActionRow,
            binding.cardDescription,
            binding.cardSimilarScans,
            binding.cardAlternatives,
            binding.cardFeedback,
        ).filter { it.visibility == View.VISIBLE }

        cards.forEachIndexed { index, view ->
            view.translationY = 100f
            view.alpha = 0f
            view.animate()
                .translationY(0f)
                .alpha(1f)
                .setDuration(400)
                .setStartDelay((index * 80).toLong())
                .setInterpolator(DecelerateInterpolator())
                .start()
        }
    }

    override fun onDestroy() {
        skeletonAnimator?.cancel()
        skeletonAnimator = null
        super.onDestroy()
    }

    companion object {
        const val EXTRA_SCAN_ID = "extra_scan_id"

        /** Set by [com.plantdiseases.app.ui.analysis.AnalysisActivity] only.
         *  Every other entry point (gallery, plant timeline, notifications)
         *  is opening history, and history does not buzz. */
        const val EXTRA_FRESH_SCAN = "extra_fresh_scan"

        private const val LOW_CONFIDENCE_FALLBACK = 0.5f
        private const val VERY_LOW_CONFIDENCE_FALLBACK = 0.4f
        private const val DISEASE_APPEARANCE_TAG = "disease_appearance"
    }
}
