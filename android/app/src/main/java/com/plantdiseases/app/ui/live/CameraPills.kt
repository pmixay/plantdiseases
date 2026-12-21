package com.plantdiseases.app.ui.live

import android.content.res.Resources
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import com.plantdiseases.app.R

/** Single-line captions. Cache the glyph widths and baseline once, outside the draw loop. */
internal class CameraPills(resources: Resources) {
    private val dp = resources.displayMetrics.density
    private val gap = 4 * dp
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        textSize = resources.getDimension(R.dimen.text_caption)
        typeface = Typeface.DEFAULT_BOLD
        textAlign = Paint.Align.CENTER
        strokeWidth = 2 * dp
    }
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(16, 33, 26)
    }
    private val metrics = ink.fontMetrics
    private val height = metrics.descent - metrics.ascent + 10 * dp
    private val baseline = 5 * dp - metrics.ascent
    private val labels = CameraLabel.entries.map { resources.getString(it.text) }
    private val widths = FloatArray(labels.size) { ink.measureText(labels[it]) + 20 * dp }
    private val bounds = RectF()
    private var ring: RectF? = null
    private val rects = Array(3) { RectF() }
    private val texts = IntArray(rects.size)
    private var count = 0

    fun begin(viewport: RectF, top: Int, bottom: Int, coverageRing: RectF?) {
        bounds.set(viewport.left, maxOf(top.toFloat(), viewport.top), viewport.right, minOf(bottom.toFloat(), viewport.bottom))
        bounds.inset(2 * gap, 2 * gap)
        ring = coverageRing
        count = 0
    }

    fun placeEdge(label: CameraLabel): RectF? {
        val x = when (label.edge) {
            Edge.LEFT -> bounds.left
            Edge.RIGHT -> bounds.right
            else -> bounds.centerX()
        }
        val y = when (label.edge) {
            Edge.TOP -> bounds.top
            Edge.BOTTOM -> bounds.bottom
            else -> bounds.centerY() - height / 2
        }
        val atEdge = place(label, x, y)
        if (atEdge != null) return atEdge
        // The AR ring occupies the top right of some letterboxed previews.
        return when (label.edge) {
            Edge.TOP, Edge.BOTTOM -> place(label, bounds.left, y)
            else -> place(label, x, y + height + gap) ?: place(label, x, bounds.bottom)
        }
    }

    fun placeLeaf(label: CameraLabel, box: RectF): RectF? {
        if (box.bottom < bounds.top || box.top > bounds.bottom) return null
        val x = box.centerX()
        val above = box.top - height - 2 * gap
        val below = box.bottom + 2 * gap
        return place(label, x, above) ?: place(label, x, below)
            ?: place(label, x, above - height - gap) ?: place(label, x, below + height + gap)
            ?: place(label, x, box.centerY() - height / 2)
    }

    private fun place(label: CameraLabel, x: Float, y: Float): RectF? {
        val width = widths[label.ordinal]
        if (count == rects.size || width > bounds.width() || height > bounds.height()) return null
        val left = (x - width / 2).coerceIn(bounds.left, maxOf(bounds.left, bounds.right - width))
        val top = y.coerceIn(bounds.top, maxOf(bounds.top, bounds.bottom - height))
        val rect = rects[count]
        rect.set(left, top, left + width, top + height)
        if (ring?.let { overlaps(rect, it) } == true) return null
        for (i in 0 until count) {
            if (overlaps(rect, rects[i])) return null
        }
        texts[count++] = label.ordinal
        return rect
    }

    private fun overlaps(a: RectF, b: RectF) =
        a.left < b.right + gap && a.right + gap > b.left && a.top < b.bottom + gap && a.bottom + gap > b.top

    /** All leaders go underneath the opaque pills, including when two boxes coincide. */
    fun connect(canvas: Canvas, pill: RectF, box: RectF) {
        val x = box.centerX().coerceIn(bounds.left, bounds.right)
        val y = pill.centerY().coerceIn(box.top, box.bottom).coerceIn(bounds.top, bounds.bottom)
        canvas.drawLine(pill.centerX(), pill.centerY(), x, y, ink)
        canvas.drawCircle(x, y, 3 * dp, ink)
    }

    fun draw(canvas: Canvas) {
        for (i in 0 until count) {
            val rect = rects[i]
            canvas.drawRoundRect(rect, height / 2, height / 2, fill)
            canvas.drawText(labels[texts[i]], rect.centerX(), rect.top + baseline, ink)
        }
    }
}
