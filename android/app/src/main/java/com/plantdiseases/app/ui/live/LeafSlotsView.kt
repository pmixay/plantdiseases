package com.plantdiseases.app.ui.live

import android.content.Context
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.os.SystemClock
import android.util.AttributeSet
import android.view.View
import com.plantdiseases.app.R
import com.plantdiseases.app.util.live.CollectedLeaf
import com.plantdiseases.app.util.live.ScanPlan

/**
 * One place for each leaf the scan waits for. A place fills with the leaf's own photo, which is also
 * the only count on the screen, and small bars on it say how many of its sides are photographed. The size fits eight places, so nothing moves when the goal grows.
 * Before the first leaf is seen there is one empty place.
 */
class LeafSlotsView(context: Context, attrs: AttributeSet? = null) : View(context, attrs) {
    private class Slot(var leaf: CollectedLeaf, val filledAt: Long) {
        val photo = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        val fit = Matrix()
    }

    private val dp = resources.displayMetrics.density
    private val gap = 6 * dp
    private val accent = context.getColor(R.color.live_accent)
    private val shade = context.getColor(R.color.live_ink)
    private val empty = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1.5f * dp
        color = context.getColor(R.color.live_slot)
    }
    private val filled = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 2 * dp
        color = accent
    }
    private val bar = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
    }
    private val square = RectF()
    private val slots = ArrayList<Slot>()
    private var goal = 0
    private var wanted = 1
    private var side = 0f

    /** [sides] is how many photos each leaf needs, every one from another side. */
    internal fun show(goal: Int, collected: List<CollectedLeaf>, sides: Int = 1) {
        val now = SystemClock.uptimeMillis()
        var changed = goal != this.goal || collected.size != slots.size || sides != wanted
        this.goal = goal
        wanted = sides
        while (slots.size > collected.size) slots.removeAt(slots.lastIndex)
        for ((index, leaf) in collected.withIndex()) {
            val slot = slots.getOrNull(index)
            if (slot?.leaf === leaf) continue
            changed = true
            if (slot != null && slot.leaf.id == leaf.id) {
                // The same leaf with a better photo. It has popped already.
                slot.leaf = leaf
                fit(slot)
            } else {
                val next = Slot(leaf, now)
                fit(next)
                if (slot == null) slots.add(next) else slots[index] = next
            }
        }
        if (!changed) return
        contentDescription = if (goal == 0) null else resources.getString(R.string.live_scan_slots, collected.size, goal)
        invalidate()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val places = ScanPlan.MAX_LEAVES
        val inner = width - paddingLeft - paddingRight - 2 * gap
        side = ((inner - (places - 1) * gap) / places).coerceIn(0f, MAX_SIDE_DP * dp)
        // Room for the moment a filled place is larger than its size.
        setMeasuredDimension(width, resolveSize((side + 2 * gap).toInt() + paddingTop + paddingBottom, heightMeasureSpec))
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        for (slot in slots) fit(slot)
    }

    /** Centre-crops the photo into a square around zero. */
    private fun fit(slot: Slot) {
        val bitmap = slot.leaf.thumbnail
        if (bitmap == null) {
            slot.photo.shader = null
            slot.photo.color = accent
            return
        }
        val scale = side / minOf(bitmap.width, bitmap.height).coerceAtLeast(1)
        slot.fit.setScale(scale, scale)
        slot.fit.postTranslate(-bitmap.width * scale / 2, -bitmap.height * scale / 2)
        val shader = BitmapShader(bitmap, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
        shader.setLocalMatrix(slot.fit)
        slot.photo.shader = shader
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val now = SystemClock.uptimeMillis()
        val half = side / 2
        val radius = side * 0.28f
        square.set(-half, -half, half, half)
        var moving = false
        for (index in 0 until maxOf(goal, slots.size, 1)) {
            canvas.save()
            canvas.translate(paddingLeft + gap + half + index * (side + gap), paddingTop + gap + half)
            val slot = if (index < slots.size) slots[index] else null
            if (slot == null) {
                canvas.drawRoundRect(square, radius, radius, empty)
            } else {
                val part = (now - slot.filledAt) / POP_MS
                if (part < 1f) {
                    moving = true
                    canvas.drawRoundRect(square, radius, radius, empty)
                }
                val scale = popScale(part)
                canvas.scale(scale, scale)
                canvas.drawRoundRect(square, radius, radius, slot.photo)
                val done = slot.leaf.sides >= wanted
                if (!done) drawSides(canvas, slot.leaf.sides)
                canvas.drawRoundRect(square, radius, radius, if (done) filled else empty)
            }
            canvas.restore()
        }
        if (moving) postInvalidateOnAnimation()
    }

    /** One bar for each side along the lower edge of the photo. A dark line under them keeps them visible on a bright leaf. */
    private fun drawSides(canvas: Canvas, taken: Int) {
        val whole = side * 0.64f
        val step = whole / wanted
        val y = side * 0.3f
        for (index in 0 until wanted) {
            val left = -whole / 2 + index * step + side * 0.05f
            val right = left + step - side * 0.1f
            bar.strokeWidth = side * 0.15f
            bar.color = shade
            canvas.drawLine(left, y, right, y, bar)
            bar.strokeWidth = side * 0.08f
            bar.color = if (index < taken) accent else MISSING
            canvas.drawLine(left, y, right, y, bar)
        }
    }

    private companion object {
        const val MISSING = 0x80FFFFFF.toInt()
        const val MAX_SIDE_DP = 44f
        const val POP_MS = 260f
    }
}
