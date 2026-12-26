package com.plantdiseases.app.ui.live

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import com.plantdiseases.app.R
import com.plantdiseases.app.util.live.Hint

/** The one short label on the picture. Its texts are measured once, outside the draw loop. */
internal class CameraPills(context: Context) {
    private val dp = context.resources.displayMetrics.density
    private val gap = 6 * dp
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        textSize = context.resources.getDimension(R.dimen.text_body_sm)
        typeface = Typeface.DEFAULT_BOLD
        textAlign = Paint.Align.CENTER
    }
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = context.getColor(R.color.live_ink) }
    private val metrics = ink.fontMetrics
    private val height = metrics.descent - metrics.ascent + 10 * dp
    private val baseline = 5 * dp - metrics.ascent
    private val labels = Hint.entries.map { hint -> hint.pill()?.let { context.getString(it) }.orEmpty() }
    private val widths = FloatArray(labels.size) { ink.measureText(labels[it]) + 22 * dp }
    private val rect = RectF()
    private var above = true

    /** Above the leaf if there is room in [space], else below it, else on it. */
    fun draw(canvas: Canvas, hint: Hint, leaf: RectF, space: RectF, alpha: Float) {
        val label = labels[hint.ordinal]
        val width = widths[hint.ordinal]
        if (label.isEmpty() || width > space.width() || !RectF.intersects(leaf, space)) return
        val room = leaf.top - space.top - height - gap
        // Changing sides needs some spare room, so that the pill does not jump at the limit.
        above = room >= if (above) 0f else gap * 2
        val top = when {
            above -> leaf.top - gap - height
            leaf.bottom + gap + height <= space.bottom -> leaf.bottom + gap
            else -> maxOf(leaf.top, space.top) + gap
        }
        val left = (leaf.centerX() - width / 2).coerceIn(space.left, space.right - width)
        rect.set(left, top, left + width, top + height)
        fill.alpha = (alpha * 235).toInt()
        ink.alpha = (alpha * 255).toInt()
        canvas.drawRoundRect(rect, height / 2, height / 2, fill)
        canvas.drawText(label, rect.centerX(), rect.top + baseline, ink)
    }
}
