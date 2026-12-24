package com.plantdiseases.app.ui.pro

import android.content.res.Configuration
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.children
import androidx.core.view.descendants
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.billing.ProUi
import com.plantdiseases.app.databinding.ActivityProBinding
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.util.Locale

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PlanComparisonTest {
    @After
    fun closeHiddenPlans() {
        ProActivity.openWhileHidden = false
    }

    /** Plans are hidden in 2.0 (`ProUi.ENABLED`); delete this when they come back in 2.1. */
    @Test
    fun plansScreenClosesItselfWhilePlansAreHidden() {
        assertThat(ProUi.ENABLED).isFalse()
        val activity = Robolectric.buildActivity(ProActivity::class.java).create().get()
        assertThat(activity.isFinishing).isTrue()
    }

    @Test
    fun theGuestNoteNamesTheLiveScanInBothLanguages() {
        for ((language, scan) in listOf("en" to "1 live scan", "ru" to "1 живой скан")) {
            val app = RuntimeEnvironment.getApplication()
            val config = Configuration(app.resources.configuration).apply { setLocale(Locale.forLanguageTag(language)) }
            assertThat(app.createConfigurationContext(config).getString(R.string.plan_free_guest_note)).contains(scan)
        }
    }

    @Test
    @Config(qualifiers = "ru-w320dp-h640dp-mdpi")
    fun comparisonKeepsDailyLimitsUnderTheirHeadingsOnSmallScreens() {
        ProActivity.openWhileHidden = true
        val activity = Robolectric.buildActivity(ProActivity::class.java).create().get()
        val binding = ActivityProBinding.bind(activity.findViewById<LinearLayout>(R.id.comparison_header).parent as View)
        val density = activity.resources.displayMetrics.density
        binding.root.measure(
            View.MeasureSpec.makeMeasureSpec((320 * density).toInt(), View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec((640 * density).toInt(), View.MeasureSpec.EXACTLY),
        )
        binding.root.layout(0, 0, binding.root.measuredWidth, binding.root.measuredHeight)
        val header = binding.comparisonHeader.getChildAt(0) as LinearLayout
        val rows = binding.comparisonRows.children.filterIsInstance<LinearLayout>().toList()
        val table = rows.map { row -> row.children.map { (it as TextView).text.toString() }.toList() }
        assertThat(table.first()).containsExactly(activity.getString(R.string.compare_scans), "15", "30", "60").inOrder()
        // Live scans have their own ladder (account-server/app/services/entitlements.py).
        assertThat(table).contains(listOf(activity.getString(R.string.compare_live), "3", "7", "15"))
        assertThat(rows.flatMap { it.children.filterIsInstance<TextView>().map { cell -> cell.text.toString() } })
            .containsNoneOf("∞", "\u2014", "\u2013", "\u00b7")
        assertThat(binding.proScroll.height).isGreaterThan((100 * density).toInt())
        assertThat(binding.proScroll.descendants.toList()).contains(binding.planControls)
        assertThat(binding.planControls.top).isAtLeast(binding.comparisonRows.bottom)
        binding.proScroll.scrollTo(0, binding.planControls.bottom)
        assertThat(binding.proScroll.scrollY).isGreaterThan(0)
        assertThat(binding.planControls.bottom - binding.proScroll.scrollY).isAtMost(binding.proScroll.height)
        val annualPrice = binding.selectPro.text.toString()
        binding.selectPro.performClick()
        binding.btnPeriodMonthly.performClick()
        assertThat(binding.selectPro.isSelected).isTrue()
        assertThat(binding.selectPro.text.toString()).isNotEqualTo(annualPrice)
        assertThat(binding.btnSubscribe.visibility).isEqualTo(View.GONE)
        for (row in rows) {
            assertThat(row.childCount).isEqualTo(4)
            for (index in 0..3) {
                assertThat(row.getChildAt(index).width).isEqualTo(header.getChildAt(index).width)
                assertThat(row.getChildAt(index).height).isAtLeast((48 * density).toInt())
            }
        }
    }
}
