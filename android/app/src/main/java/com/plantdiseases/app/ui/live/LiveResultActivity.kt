package com.plantdiseases.app.ui.live

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.widget.LinearLayout
import android.widget.ScrollView
import androidx.activity.OnBackPressedCallback
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.isVisible
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.GuideDataProvider
import com.plantdiseases.app.data.repository.LiveScanRepository
import com.plantdiseases.app.databinding.ActivityLiveResultBinding
import com.plantdiseases.app.databinding.LiveResultRowBinding
import com.plantdiseases.app.ui.common.MeteredAccessUi
import com.plantdiseases.app.ui.common.SpeciesInfoCardView
import com.plantdiseases.app.ui.guide.GuideDetailActivity
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.live.CombinedLiveVerdict
import com.plantdiseases.app.util.live.LiveLeafRow
import com.plantdiseases.app.util.live.LiveResultSession
import com.plantdiseases.app.util.live.LiveSessionHolder
import com.plantdiseases.app.util.live.ReviewStage
import com.plantdiseases.app.util.live.combineLiveVerdict
import com.plantdiseases.app.util.localizedSpeciesName
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject
import kotlinx.coroutines.launch

@AndroidEntryPoint
class LiveResultActivity : AppCompatActivity() {
    @Inject lateinit var liveScans: LiveScanRepository

    @Inject lateinit var auth: AuthRepository

    private lateinit var binding: ActivityLiveResultBinding
    private lateinit var session: LiveResultSession
    private lateinit var images: LiveResultImages
    private val content by lazy { LiveResultContent(this) }
    private var selected = -1
    private var rows = emptyList<LiveLeafRow>()
    private var dialog: AlertDialog? = null
    private var limit: AlertDialog? = null
    private var closing = false

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        session = LiveSessionHolder.find(intent.getStringExtra(PASS_ID)) ?: run {
            finish()
            return
        }
        if (!ownsSession()) {
            close(false)
            return
        }
        // Keep submitted frames out of the system's recent-apps snapshot. Screenshots stay allowed.
        if (Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false)
        binding = ActivityLiveResultBinding.inflate(layoutInflater)
        setContentView(binding.root)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        ViewCompat.setOnApplyWindowInsetsListener(binding.root) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        images = LiveResultImages(this, binding)
        selected = savedInstanceState?.getInt(LEAF_INDEX, -1) ?: -1
        bindActions()
        images.overview(session)
        lifecycleScope.launch {
            auth.state.collect { if (!ownsSession()) close(false) }
        }
        lifecycleScope.launch {
            session.stage.collect { stage ->
                if (!closing && !isFinishing) {
                    if (stage == ReviewStage.CLOSED) finish() else render(stage)
                }
            }
        }
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                session.stage.collect { if (it == ReviewStage.DONE) showLimit() }
            }
        }
        session.start(liveScans, LocaleHelper.getSavedLanguage(this))
    }

    private fun ownsSession() = (auth.state.value as? AuthState.Authenticated)?.session?.sessionId == session.owner

    private fun canInteract() =
        !closing && !isFinishing && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) && ownsSession()

    private fun bindActions() {
        binding.navigation.setOnClickListener { back() }
        binding.newScan.setOnClickListener { requestClose(true) }
        binding.previousLeaf.setOnClickListener { showLeaf(selected - 1) }
        binding.nextLeaf.setOnClickListener { showLeaf(selected + 1) }
        binding.shareReport.setOnClickListener {
            shareLiveReport(session.review.report) {
                canInteract() && session.stage.value == ReviewStage.DONE
            }
        }
        binding.species.setOnClickListener { showSpecies() }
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

    private fun requestClose(restart: Boolean) {
        if (!canInteract() || dialog?.isShowing == true) return
        if (session.stage.value == ReviewStage.DONE) {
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
        val openScanner = restart && ownsSession() && LiveSessionHolder.find(session.review.passId) === session
        LiveSessionHolder.close(session)
        if (openScanner) startActivity(Intent(this, LiveScanActivity::class.java))
        finish()
    }

    private fun render(stage: ReviewStage) {
        val done = stage == ReviewStage.DONE
        val checked = done || stage == ReviewStage.IDENTIFYING
        val frames = session.review.frames
        binding.checkProgress.isVisible = !done
        binding.shareReport.isVisible = done
        binding.checkStatus.text = when {
            session.denial != null -> MeteredAccessUi.body(this, requireNotNull(session.denial))
            frames.isEmpty() -> getString(R.string.live_scan_no_selection)
            stage == ReviewStage.SENDING -> getString(R.string.live_scan_sending)
            stage == ReviewStage.CHECKING && frames.size == 1 -> getString(R.string.live_scan_checking_one)
            stage == ReviewStage.CHECKING -> getString(R.string.live_scan_checking_leaves, frames.size)
            session.failed -> getString(R.string.live_scan_failed)
            else -> getString(R.string.live_scan_check_done, frames.size)
        }
        val match = session.species
        binding.species.isClickable = match != null
        binding.species.isFocusable = match != null
        binding.species.setIconResource(if (match != null) R.drawable.ic_info_outline else 0)
        binding.species.text = when {
            match != null -> listOfNotNull(match.scientificName, speciesDisplay()).distinct().joinToString("\n")
            !done && session.overview != null -> getString(R.string.live_scan_plant_wait)
            else -> getString(R.string.live_scan_plant_failed)
        }
        binding.plantStatus.root.isVisible = checked && frames.isNotEmpty()
        binding.leavesTitle.isVisible = checked && frames.isNotEmpty()
        if (!checked) return
        if (rows.isEmpty() && frames.isNotEmpty()) {
            rows = session.rows()
            val combined = combineLiveVerdict(rows)
            content.plant(binding, combined)
            findings(combined)
            rows.forEachIndexed { index, row ->
                val item = addRow(binding.leaves, index)
                item.rowTitle.text = getString(R.string.live_scan_leaf, index + 1, content.name(row.answer))
                item.rowDetail.text = content.detail(row)
                item.root.setOnClickListener { showLeaf(index) }
            }
            if (selected in rows.indices) showLeaf(selected) else showPlant()
        }
    }

    private fun addRow(container: LinearLayout, index: Int): LiveResultRowBinding {
        val item = LiveResultRowBinding.inflate(layoutInflater, container, false)
        container.addView(item.root)
        images.photo(item.thumbnail, session.review.frames[index], rows[index].state, small = true)
        return item
    }

    private fun findings(result: CombinedLiveVerdict) {
        binding.diseasesTitle.isVisible = result.diseases.isNotEmpty()
        result.diseases.forEach { disease ->
            val index = rows.indexOfFirst { it.id == disease.bestLeafId }
            val item = addRow(binding.diseases, index)
            val answer = requireNotNull(rows[index].answer)
            item.rowTitle.text = content.count(answer, disease.count, result.checked)
            val article = GuideDataProvider.guideIdForDisease(disease.classKey)
            if (article == null) {
                item.rowDetail.text = getString(R.string.live_scan_leaf_number, index + 1)
                item.root.setOnClickListener { showLeaf(index) }
            } else {
                item.rowDetail.setText(R.string.live_scan_guide)
                item.rowDetail.setTextColor(getColor(R.color.primary))
                item.root.setOnClickListener { GuideDetailActivity.start(this, article) }
            }
        }
    }

    private fun showPlant() {
        selected = -1
        images.reset()
        binding.plantScroll.isVisible = true
        binding.leafScroll.isVisible = false
        binding.pageTitle.setText(R.string.live_scan_results)
        binding.navigation.setImageResource(R.drawable.ic_close)
        binding.navigation.contentDescription = getString(R.string.close)
    }

    private fun showLeaf(index: Int) {
        val frame = session.review.frames.getOrNull(index) ?: return
        val row = rows.getOrNull(index) ?: return
        selected = index
        binding.plantScroll.isVisible = false
        binding.leafScroll.isVisible = true
        binding.pageTitle.text = getString(R.string.live_scan_leaf_number, index + 1)
        binding.navigation.setImageResource(R.drawable.ic_back)
        binding.navigation.contentDescription = getString(R.string.live_scan_back)
        binding.previousLeaf.isVisible = index > 0
        binding.nextLeaf.isVisible = index < rows.lastIndex
        binding.leafImage.contentDescription = getString(R.string.live_scan_capture_thumbnail, index + 1)
        images.leaf(frame, row)
        content.leaf(binding, row)
        binding.leafScroll.scrollTo(0, 0)
    }

    private fun speciesDisplay() = localizedSpeciesName(
        session.species?.scientificName,
        session.species?.displayCommonName,
        LocaleHelper.isRussian(this),
    )

    private fun showSpecies() {
        if (!canInteract() || dialog?.isShowing == true) return
        val match = session.species ?: return
        val card = SpeciesInfoCardView(this)
        // A null scope keeps this card local. Enrichment uses persistent caches.
        card.bind(null, match.scientificName, match.displayCommonName)
        dialog = AlertDialog.Builder(this)
            .setTitle(R.string.live_scan_plant_match)
            .setView(ScrollView(this).apply { addView(card) })
            .setPositiveButton(android.R.string.ok, null)
            .show()
    }

    private fun showLimit() {
        if (!canInteract() || dialog?.isShowing == true || session.limitShown) return
        val error = session.denial ?: return
        val popup = MeteredAccessUi.createDialog(this, error) ?: return
        limit = popup
        session.limitShown = true
        popup.show()
    }

    override fun onPause() {
        super.onPause()
        if (limit?.isShowing == true) {
            session.limitShown = false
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
        if (::session.isInitialized && (isFinishing || !isChangingConfigurations)) {
            LiveSessionHolder.close(session)
        }
        super.onDestroy()
    }

    companion object {
        private const val PASS_ID = "live_pass"
        private const val LEAF_INDEX = "selected_leaf"

        internal fun intent(context: Context, passId: String): Intent =
            Intent(context, LiveResultActivity::class.java).putExtra(PASS_ID, passId)
    }
}
