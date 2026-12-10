package com.plantdiseases.app.ui.common

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.content.ContextCompat
import com.google.android.material.card.MaterialCardView
import com.plantdiseases.app.R
import kotlin.math.ceil

/**
 * Shared, Context-scoped row/card builders used by every rebuilt collapsible section —
 * the plant screen's About / Fertiliser / Tips bodies and every Garden hub section. They
 * exist so all of those bodies share one visual language (the same card, icon circle and
 * type scale as the rest of the app) instead of each screen inventing its own TextView.
 */

internal fun Context.dpx(value: Int): Int = (value * resources.displayMetrics.density).toInt()

internal fun Context.selectableForeground(): Drawable? {
    val outValue = TypedValue()
    theme.resolveAttribute(android.R.attr.selectableItemBackground, outValue, true)
    return ContextCompat.getDrawable(this, outValue.resourceId)
}

/** The panel every section body sits in — matches @style/App.GlassCard in code. */
internal fun Context.sectionCard(): MaterialCardView = MaterialCardView(this).apply {
    radius = resources.getDimension(R.dimen.radius_md)
    cardElevation = 0f
    strokeWidth = dpx(1)
    strokeColor = ContextCompat.getColor(this@sectionCard, R.color.card_stroke)
    setCardBackgroundColor(ContextCompat.getColor(this@sectionCard, R.color.surface))
    layoutParams = LinearLayout.LayoutParams(
        LinearLayout.LayoutParams.MATCH_PARENT,
        LinearLayout.LayoutParams.WRAP_CONTENT,
    ).apply { bottomMargin = dpx(10) }
}

/** A vertical column with the standard inner padding, to be added to a [sectionCard]. */
internal fun Context.cardColumn(): LinearLayout = LinearLayout(this).apply {
    orientation = LinearLayout.VERTICAL
    setPadding(dpx(14), dpx(14), dpx(14), dpx(14))
}

/** Small heading inside a card, e.g. "Feeding schedule". */
internal fun Context.cardHeading(text: String): TextView = TextView(this).apply {
    this.text = text
    setTextColor(ContextCompat.getColor(this@cardHeading, R.color.on_surface))
    typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    setTextSize(TypedValue.COMPLEX_UNIT_PX, resources.getDimension(R.dimen.text_title_sm))
    setPadding(0, 0, 0, dpx(6))
}

/**
 * Fact row with a tinted icon circle, used by the About fact card and the Fertiliser
 * schedule: the icon, then a [FactTextBlock] holding the label and the value. A value
 * that fits on the label's line whole ("Moderate", an NPK ratio) sits there, right
 * aligned; anything longer (a native-range sentence, a long RU group name) stacks
 * UNDER the label and runs the full width of the row.
 */
internal fun Context.factRow(iconRes: Int, label: String, value: String): View =
    LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        // TOP, not CENTER_VERTICAL: a wrapped value would otherwise float the
        // icon to the middle of the block instead of beside its first line.
        gravity = Gravity.TOP
        setPadding(0, dpx(7), 0, dpx(7))
        addView(
            ImageView(this@factRow).apply {
                setImageResource(iconRes)
                setBackgroundResource(R.drawable.bg_icon_circle)
                setPadding(dpx(7), dpx(7), dpx(7), dpx(7))
                imageTintList = ColorStateList.valueOf(
                    ContextCompat.getColor(this@factRow, R.color.primary),
                )
            },
            LinearLayout.LayoutParams(dpx(32), dpx(32)),
        )
        val labelView = TextView(this@factRow).apply {
            text = label
            ellipsize = TextUtils.TruncateAt.END
            setTextColor(ContextCompat.getColor(this@factRow, R.color.on_surface))
            setTextSize(TypedValue.COMPLEX_UNIT_PX, resources.getDimension(R.dimen.text_body_sm))
        }
        val valueView = TextView(this@factRow).apply {
            text = value
            setTextColor(ContextCompat.getColor(this@factRow, R.color.on_surface))
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setTextSize(TypedValue.COMPLEX_UNIT_PX, resources.getDimension(R.dimen.text_body))
            setLineSpacing(dpx(3).toFloat(), 1f)
        }
        addView(
            FactTextBlock(this@factRow, labelView, valueView, gap = dpx(12), stackGap = dpx(3)),
            // 0dp + weight: the block takes whatever the icon leaves, so a long
            // value wraps inside the row instead of widening it.
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                .apply { marginStart = dpx(12) },
        )
    }

/**
 * Label and value of a [factRow]. They share one line only when both fit there whole,
 * measured against the width the row actually has; otherwise the value moves under the
 * label and both get the full width. Splitting the line by weights instead (or by a
 * character count) squeezed both columns at once: a two-line label beside a value
 * broken mid-word ("декоративно-лиственны" over a lone "х").
 */
internal class FactTextBlock(
    context: Context,
    private val labelView: TextView,
    private val valueView: TextView,
    private val gap: Int,
    private val stackGap: Int,
) : LinearLayout(context) {

    /** Whether the value shares the label's line; null until the first measure. */
    var oneLine: Boolean? = null
        private set

    init {
        addView(labelView, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        addView(valueView, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        arrange(oneLine = true)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val available = MeasureSpec.getSize(widthMeasureSpec) - paddingLeft - paddingRight
        val fits = MeasureSpec.getMode(widthMeasureSpec) == MeasureSpec.UNSPECIFIED ||
            textWidth(labelView) + gap + textWidth(valueView) <= available
        arrange(fits)
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    }

    private fun textWidth(view: TextView): Int =
        ceil(view.paint.measureText(view.text.toString())).toInt() +
            view.compoundPaddingLeft + view.compoundPaddingRight

    // Only on a change: every setter below requests a layout, and repeating them
    // from onMeasure on a stable row would keep re-scheduling one.
    private fun arrange(oneLine: Boolean) {
        if (this.oneLine == oneLine) return
        this.oneLine = oneLine
        val label = labelView.layoutParams as LayoutParams
        val value = valueView.layoutParams as LayoutParams
        if (oneLine) {
            orientation = HORIZONTAL
            label.width = 0
            label.weight = 1f
            label.marginEnd = gap
            value.width = LayoutParams.WRAP_CONTENT
            value.topMargin = 0
            labelView.maxLines = 1
            valueView.gravity = Gravity.END
        } else {
            orientation = VERTICAL
            label.width = LayoutParams.MATCH_PARENT
            label.weight = 0f
            label.marginEnd = 0
            value.width = LayoutParams.MATCH_PARENT
            value.topMargin = stackGap
            labelView.maxLines = 2
            valueView.gravity = Gravity.START
        }
        labelView.layoutParams = label
        valueView.layoutParams = value
    }
}

/** A single advice line: coloured dot, then wrapping text. */
internal fun Context.bulletRow(text: String, dotColor: Int = R.color.primary): View =
    LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        setPadding(0, dpx(6), 0, dpx(6))
        addView(
            View(this@bulletRow).apply {
                setBackgroundResource(R.drawable.bg_status_dot)
                backgroundTintList = ColorStateList.valueOf(
                    ContextCompat.getColor(this@bulletRow, dotColor),
                )
            },
            LinearLayout.LayoutParams(dpx(7), dpx(7)).apply { topMargin = dpx(6) },
        )
        addView(
            TextView(this@bulletRow).apply {
                this.text = text
                setTextColor(ContextCompat.getColor(this@bulletRow, R.color.on_surface))
                setLineSpacing(dpx(3).toFloat(), 1f)
                setTextSize(TypedValue.COMPLEX_UNIT_PX, resources.getDimension(R.dimen.text_body))
            },
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = dpx(10)
            },
        )
    }

/** Thin rule between rows inside a section body. */
internal fun Context.rowDivider(): View = View(this).apply {
    setBackgroundColor(ContextCompat.getColor(this@rowDivider, R.color.divider))
    layoutParams = LinearLayout.LayoutParams(
        LinearLayout.LayoutParams.MATCH_PARENT,
        (1f * resources.displayMetrics.density).toInt(),
    )
    alpha = 0.5f
}

/**
 * The standard Garden-hub row: icon (or photo) circle, title, optional secondary line,
 * optional trailing text, chevron when tappable. This is the visual unit of every
 * section body in the Garden hub.
 */
internal fun Context.sectionRow(
    title: String,
    subtitle: String?,
    iconRes: Int,
    trailing: String? = null,
    trailingColor: Int = R.color.on_surface,
    iconTint: Int = R.color.primary,
    thumb: ((ImageView) -> Unit)? = null,
    onClick: (() -> Unit)? = null,
): View = LinearLayout(this).apply {
    orientation = LinearLayout.HORIZONTAL
    gravity = Gravity.CENTER_VERTICAL
    setPadding(0, dpx(10), 0, dpx(10))
    if (onClick != null) {
        isClickable = true
        foreground = selectableForeground()
        setOnClickListener { onClick() }
    }
    val iconView = ImageView(this@sectionRow).apply {
        setImageResource(iconRes)
        scaleType = ImageView.ScaleType.CENTER_CROP
        clipToOutline = true
        setBackgroundResource(R.drawable.bg_icon_circle)
        if (thumb == null) {
            setPadding(dpx(7), dpx(7), dpx(7), dpx(7))
            imageTintList = ColorStateList.valueOf(ContextCompat.getColor(this@sectionRow, iconTint))
        }
    }
    addView(iconView, LinearLayout.LayoutParams(dpx(34), dpx(34)))
    thumb?.invoke(iconView)
    addView(
        LinearLayout(this@sectionRow).apply {
            orientation = LinearLayout.VERTICAL
            addView(
                TextView(this@sectionRow).apply {
                    text = title
                    textSize = 14f
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                    typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                    setTextColor(ContextCompat.getColor(this@sectionRow, R.color.on_surface))
                },
            )
            if (!subtitle.isNullOrBlank()) {
                addView(
                    TextView(this@sectionRow).apply {
                        text = subtitle
                        textSize = 12f
                        maxLines = 1
                        ellipsize = TextUtils.TruncateAt.END
                        setTextColor(
                            ContextCompat.getColor(this@sectionRow, R.color.on_surface),
                        )
                    },
                )
            }
        },
        LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            .apply { marginStart = dpx(12) },
    )
    if (!trailing.isNullOrBlank()) {
        addView(
            TextView(this@sectionRow).apply {
                text = trailing
                textSize = 13f
                setTextColor(ContextCompat.getColor(this@sectionRow, trailingColor))
            },
        )
    }
    if (onClick != null) {
        addView(
            ImageView(this@sectionRow).apply {
                setImageResource(R.drawable.ic_chevron_right)
                imageTintList = ColorStateList.valueOf(
                    ContextCompat.getColor(this@sectionRow, R.color.on_surface_secondary),
                )
            },
            LinearLayout.LayoutParams(dpx(20), dpx(20)).apply { marginStart = dpx(6) },
        )
    }
}
