package com.plantdiseases.app.ui.live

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
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.LeafState
import com.plantdiseases.app.util.live.SensitivityCell
import com.plantdiseases.app.util.live.VisibleLeaf

/** The preview fills the shared viewport. The review fits the exact submitted photo inside the panel. */
class LiveOverlayView(context: Context, attrs: AttributeSet? = null) : View(context, attrs) {
    private val dp = resources.displayMetrics.density
    private val marker = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.STROKE
        strokeWidth = dp * 2.5f
        strokeCap = Paint.Cap.ROUND
        setShadowLayer(strokeWidth, 0f, 0f, Color.BLACK)
    }
    private val badge = Paint(Paint.ANTI_ALIAS_FLAG)
    private val photo = Paint(Paint.FILTER_BITMAP_FLAG)
    private val label = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(16, 33, 26)
        textSize = resources.getDimension(com.plantdiseases.app.R.dimen.text_caption)
        isFakeBoldText = true
    }
    private var leaves: List<VisibleLeaf> = emptyList()
    private var image: Bitmap? = null
    private var coverage: ArProgress? = null
    private var cells: List<SensitivityCell> = emptyList()
    private val glow = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(
            0f,
            0f,
            1f,
            intArrayOf(0xFFFFF1A2.toInt(), 0xDEFFA42D.toInt(), 0x00FF9721),
            floatArrayOf(0f, 0.45f, 1f),
            Shader.TileMode.CLAMP,
        )
    }
    private val arc = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp * 3f
        strokeCap = Paint.Cap.ROUND
    }
    private val viewport = RectF()
    private val outline = RectF()
    private val retiredImages = mutableListOf<Bitmap>()

    internal fun show(next: List<VisibleLeaf>, frame: Bitmap? = null, progress: ArProgress? = null) {
        // A hardware canvas can still be drawing the previous bitmap after an invalidate.
        image?.takeIf { it !== frame }?.let(retiredImages::add)
        image = frame
        coverage = progress
        cells = emptyList()
        leaves = next.filter { it.box.valid }
        postInvalidateOnAnimation()
        if (frame == null) post { if (image == null) recycleRetiredImages() }
    }

    internal fun highlight(next: List<SensitivityCell>) {
        cells = next.filter { it.box.valid && it.strength in 0f..1f }
        postInvalidateOnAnimation()
    }

    override fun onDetachedFromWindow() {
        image?.let { bitmap ->
            if (!bitmap.isRecycled) bitmap.recycle()
        }
        image = null
        recycleRetiredImages()
        super.onDetachedFromWindow()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        // Recycle only at the start of a later draw. This gives the hardware
        // renderer time to finish the draw that used the previous bitmap.
        recycleRetiredImages()
        viewport.set(0f, 0f, width.toFloat(), height.toFloat())
        val bitmap = image
        if (bitmap != null) {
            val scale = minOf(viewport.width() / bitmap.width, viewport.height() / bitmap.height)
            viewport.inset((width - scale * bitmap.width) / 2f, (height - scale * bitmap.height) / 2f)
            canvas.drawBitmap(bitmap, null, viewport, photo)
            if (cells.isNotEmpty()) drawSensitivity(canvas)
        }
        if (coverage?.needsAnchor == true || (leaves.isEmpty() && bitmap == null)) drawReticle(canvas)
        leaves.forEach { drawLeaf(canvas, it) }
        coverage?.takeIf { !it.needsAnchor }?.let { drawCoverage(canvas, it) }
    }

    private fun recycleRetiredImages() {
        retiredImages.forEach { bitmap ->
            if (!bitmap.isRecycled) bitmap.recycle()
        }
        retiredImages.clear()
    }

    private fun drawSensitivity(canvas: Canvas) {
        for (cell in cells) {
            val box = cell.box
            canvas.save()
            canvas.translate(
                viewport.left + (box.left + box.right) * viewport.width() * 0.5f,
                viewport.top + (box.top + box.bottom) * viewport.height() * 0.5f,
            )
            canvas.scale(box.width * viewport.width() * 0.65f, box.height * viewport.height() * 0.65f)
            glow.alpha = (112 + cell.strength * 220).toInt().coerceAtMost(220)
            canvas.drawCircle(0f, 0f, 1f, glow)
            canvas.restore()
        }
    }

    /** Two rings show the two height bands. The white segment follows the camera. */
    private fun drawCoverage(canvas: Canvas, progress: ArProgress) {
        val x = width - 49 * dp
        val y = 116 * dp
        badge.color = Color.argb(215, 16, 33, 26)
        canvas.drawCircle(x, y, 34 * dp, badge)
        val count = progress.total / 2
        val sweep = 360f / count
        repeat(progress.total) { i ->
            arc.color = when (i) {
                progress.current -> Color.WHITE
                progress.target -> Color.rgb(255, 202, 106)
                in progress.covered -> Color.rgb(130, 241, 174)
                else -> Color.rgb(83, 106, 96)
            }
            val radius = if (i < count) 19 * dp else 26 * dp
            canvas.drawArc(x - radius, y - radius, x + radius, y + radius, -90 + i % count * sweep + 6, sweep - 12, false, arc)
        }
    }

    private fun drawLeaf(canvas: Canvas, leaf: VisibleLeaf) {
        val box = leaf.box
        outline.set(
            viewport.left + box.left * viewport.width(),
            viewport.top + box.top * viewport.height(),
            viewport.left + box.right * viewport.width(),
            viewport.top + box.bottom * viewport.height(),
        )
        marker.color = when (leaf.state) {
            LeafState.SCANNING -> Color.rgb(190, 203, 198)
            LeafState.SEEN -> Color.WHITE
            LeafState.UNSURE -> Color.rgb(255, 202, 106)
            LeafState.HEALTHY -> Color.rgb(130, 241, 174)
            LeafState.DISEASED -> Color.rgb(255, 116, 113)
        }
        canvas.drawRoundRect(outline, dp * 10, dp * 10, marker)
        badge.color = marker.color
        val id = leaf.id.toString()
        val h = label.textSize + dp * 8
        val w = label.measureText(id) + dp * 14
        val x = minOf(outline.left, viewport.right - w)
        val y = minOf(outline.top, viewport.bottom - h)
        canvas.drawRoundRect(x, y, x + w, y + h, dp * 7, dp * 7, badge)
        canvas.drawText(id, x + dp * 7, y + (h - label.descent() - label.ascent()) / 2, label)
    }

    private fun drawReticle(canvas: Canvas) {
        marker.color = Color.WHITE
        val halfSide = minOf(width * 0.34f, height * 0.18f)
        val length = halfSide * 0.24f
        canvas.save()
        canvas.translate(width / 2f, height * (if (coverage == null) 0.42f else 0.5f))
        if (coverage?.needsAnchor == true) {
            canvas.drawCircle(0f, 0f, 6 * dp, marker)
            canvas.drawPoint(0f, 0f, marker)
        }
        repeat(4) {
            canvas.drawLine(-halfSide, -halfSide, -halfSide + length, -halfSide, marker)
            canvas.drawLine(-halfSide, -halfSide, -halfSide, -halfSide + length, marker)
            canvas.rotate(90f)
        }
        canvas.restore()
    }
}
