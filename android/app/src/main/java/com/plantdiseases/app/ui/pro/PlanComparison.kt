package com.plantdiseases.app.ui.pro

import android.graphics.Typeface
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.ViewCompat
import com.plantdiseases.app.R
import kotlin.math.roundToInt

private const val INCLUDED = "✓"

// Plain punctuation, as all UI text: a hyphen, never a long dash.
private const val NONE = "-"

internal fun buildPlanComparison(header: LinearLayout, rows: LinearLayout) {
    val context = header.context
    val titles = listOf(R.string.compare_feature, R.string.compare_free, R.string.plan_plus_title, R.string.plan_pro_title)
        .map(context::getString)
    val icons = listOf(0, R.drawable.ic_plan_free, R.drawable.ic_plan_plus, R.drawable.ic_plan_pro)
    header.addComparisonRow(titles, icons)

    fun feature(label: Int, free: String, plus: String, pro: String) {
        val values = listOf(context.getString(label), free, plus, pro)
        val row = rows.addComparisonRow(values)
        // Read a feature and all three limits together, even with the column titles off screen.
        row.contentDescription = values.mapIndexed { index, value ->
            val spoken = when (value) {
                INCLUDED -> context.getString(R.string.compare_included)
                NONE -> context.getString(R.string.compare_none)
                else -> value
            }
            if (index == 0) spoken else "${titles[index]} $spoken"
        }.joinToString(", ")
        ViewCompat.setScreenReaderFocusable(row, true)
    }

    feature(R.string.compare_scans, "15", "30", "60")
    feature(R.string.compare_live, "3", "7", "15")
    feature(R.string.compare_doctor, "15", "30", "60")
    feature(R.string.compare_identify, "30", "60", "120")
    feature(R.string.compare_frontier, "5", "10", "20")
    feature(R.string.compare_lunar, NONE, INCLUDED, INCLUDED)
    feature(R.string.compare_priority, NONE, context.getString(R.string.compare_high), context.getString(R.string.compare_top))
    feature(R.string.compare_better, NONE, INCLUDED, INCLUDED)
    feature(R.string.compare_steps, NONE, NONE, INCLUDED)
    feature(R.string.plan_benefit_future, NONE, INCLUDED, INCLUDED)
}

private fun LinearLayout.addComparisonRow(values: List<String>, icons: List<Int>? = null): LinearLayout {
    val row = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        isBaselineAligned = false
    }
    val padding = (8 * resources.displayMetrics.density).roundToInt()
    values.forEachIndexed { index, value ->
        val label = index == 0
        val cell = TextView(context).apply {
            text = value
            gravity = if (label) Gravity.START or Gravity.CENTER_VERTICAL else Gravity.CENTER
            setPaddingRelative(0, padding, if (label) padding else 0, padding)
            minHeight = padding * 6
            textSize = if (value == INCLUDED) 20f else 14f
            if (!label || icons != null) setTypeface(typeface, Typeface.BOLD)
            if (index == values.lastIndex) setBackgroundColor(context.getColor(R.color.surface_variant))
            setTextColor(context.getColor(if (value == INCLUDED) R.color.primary_dark else R.color.on_surface))
            if (icons != null) {
                setCompoundDrawablesWithIntrinsicBounds(0, icons[index], 0, 0)
                compoundDrawablePadding = padding / 2
                ViewCompat.setAccessibilityHeading(this, true)
            }
        }
        row.addView(cell, LinearLayout.LayoutParams(0, MATCH_PARENT, if (label) 43f else 19f))
    }
    addView(row, MATCH_PARENT, WRAP_CONTENT)
    addView(View(context).apply { setBackgroundColor(context.getColor(R.color.divider)) }, MATCH_PARENT, 1)
    return row
}
