package com.plantdiseases.app.ui.live

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.util.AttributeSet
import android.view.View
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.LeafState
import com.plantdiseases.app.util.live.SensitivityCell

/** One leaf on a result photo. [state] is null while nobody has judged it. */
internal data class LeafOutline(val box: Box, val state: LeafState? = null)

/** Where a scaled photo side starts, so that [center] stays in sight and no edge shows a gap. */
internal fun cropOffset(visible: Float, full: Float, center: Float): Float =
    (visible / 2f - full * center).coerceIn(minOf(0f, visible - full), 0f)

/**
 * A photo of the live result, cropped to fill the view like the photo of a regular result, with
 * the leaf outlines and highlights drawn at the same places.
 */
class LeafPhotoView(context: Context, attrs: AttributeSet? = null) : View(context, attrs) {
    private val dp = resources.displayMetrics.density
    private val photoPaint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val linePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp * 2.5f
        setShadowLayer(strokeWidth, 0f, 0f, Color.BLACK)
    }
    private val glowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(
            0f,
            0f,
            1f,
            intArrayOf(0xFFFFF1A2.toInt(), 0xDEFFA42D.toInt(), 0x00FF9721),
            floatArrayOf(0f, 0.45f, 1f),
            Shader.TileMode.CLAMP,
        )
    }
    private val photoRect = RectF()
    private val leafRect = RectF()
    private var photo: Bitmap? = null
    private var focus: Box? = null
    private var outlines: List<LeafOutline> = emptyList()
    private var cells: List<SensitivityCell> = emptyList()
    private var outlineAlpha = 1f
    private var fade: ValueAnimator? = null

    /** Null clears the view. [focus] is the leaf to keep in sight, or null for the middle of the photo. */
    internal fun show(photo: Bitmap?, focus: Box? = null) {
        this.photo = photo
        this.focus = focus
        outlines = emptyList()
        cells = emptyList()
        place()
        invalidate()
    }

    internal fun outline(next: List<LeafOutline>) {
        outlines = next.filter { it.box.valid }
        fade?.cancel()
        fade = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = FADE_MS
            addUpdateListener {
                outlineAlpha = it.animatedValue as Float
                invalidate()
            }
            start()
        }
    }

    internal fun highlight(next: List<SensitivityCell>) {
        cells = next.filter { it.box.valid && it.strength in 0f..1f }
        invalidate()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        place()
    }

    override fun onDetachedFromWindow() {
        fade?.end()
        super.onDetachedFromWindow()
    }

    private fun place() {
        val image = photo ?: return
        val scale = maxOf(width / image.width.toFloat(), height / image.height.toFloat())
        val fullWidth = image.width * scale
        val fullHeight = image.height * scale
        val left = cropOffset(width.toFloat(), fullWidth, focus?.centerX ?: 0.5f)
        val top = cropOffset(height.toFloat(), fullHeight, focus?.centerY ?: 0.5f)
        photoRect.set(left, top, left + fullWidth, top + fullHeight)
    }

    private fun map(box: Box) = leafRect.set(
        photoRect.left + box.left * photoRect.width(),
        photoRect.top + box.top * photoRect.height(),
        photoRect.left + box.right * photoRect.width(),
        photoRect.top + box.bottom * photoRect.height(),
    )

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val image = photo ?: return
        canvas.drawBitmap(image, null, photoRect, photoPaint)
        for (cell in cells) {
            map(cell.box)
            canvas.save()
            canvas.translate(leafRect.centerX(), leafRect.centerY())
            canvas.scale(leafRect.width() * 0.65f, leafRect.height() * 0.65f)
            glowPaint.alpha = (112 + cell.strength * 220).toInt().coerceAtMost(220)
            canvas.drawCircle(0f, 0f, 1f, glowPaint)
            canvas.restore()
        }
        for (leaf in outlines) {
            map(leaf.box)
            linePaint.color = when (leaf.state) {
                LeafState.HEALTHY -> Color.rgb(130, 241, 174)
                LeafState.DISEASED -> Color.rgb(255, 116, 113)
                LeafState.UNSURE -> Color.rgb(255, 202, 106)
                else -> Color.WHITE
            }
            linePaint.alpha = (outlineAlpha * 255).toInt()
            canvas.drawRoundRect(leafRect, dp * 10, dp * 10, linePaint)
        }
    }

    private companion object {
        const val FADE_MS = 500L
    }
}
