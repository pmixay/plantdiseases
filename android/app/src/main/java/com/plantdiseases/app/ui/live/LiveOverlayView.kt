package com.plantdiseases.app.ui.live

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.os.SystemClock
import android.util.AttributeSet
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.ViewConfiguration
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.LeafMark
import com.plantdiseases.app.util.live.LeafState
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.SensitivityCell
import com.plantdiseases.app.util.live.VisibleLeaf

internal const val MAX_OUTLINES = 8

/**
 * The leaves to outline: the tapped one, open questions, then those that have an outline already and
 * the largest. Tapping and metering still use every leaf. A skipped one gets no outline: the scan
 * does not wait for it.
 */
internal fun outlined(leaves: List<VisibleLeaf>, drawn: Set<Int>): List<VisibleLeaf> = leaves
    .filter { it.locked || !it.skipped }
    .sortedWith(
        compareByDescending<VisibleLeaf> { it.locked }
            .thenByDescending { it.flagged }
            .thenByDescending { it.id in drawn }
            .thenByDescending { it.box.width * it.box.height },
    )
    .take(MAX_OUTLINES)

/** White while looking, amber for a closer look, blue for the tapped leaf. The colour never tells the health. */
internal fun outlineColor(leaf: VisibleLeaf): Int = when {
    leaf.locked -> Color.rgb(98, 220, 255)
    leaf.flagged -> Color.rgb(255, 202, 106)
    else -> Color.WHITE
}

/** Moves the outlines from where they are now to the newest boxes. A leaf that just appeared does not travel. */
internal class OutlineEase {
    private var from: Map<Int, Box> = emptyMap()
    private var to: Map<Int, Box> = emptyMap()
    private var since = 0L

    fun move(now: Long, leaves: List<VisibleLeaf>, animate: Boolean) {
        from = if (animate) leaves.mapNotNull { leaf -> at(now, leaf.id)?.let { leaf.id to it } }.toMap() else emptyMap()
        to = leaves.associate { it.id to it.box }
        since = now
    }

    fun moving(now: Long) = from.isNotEmpty() && now - since < EASE_MS

    fun at(now: Long, id: Int): Box? {
        val end = to[id] ?: return null
        val start = from[id] ?: return end
        val rest = 1f - ((now - since).toFloat() / EASE_MS).coerceIn(0f, 1f)
        val left = rest * rest
        fun mix(a: Float, b: Float) = b + (a - b) * left
        return Box(
            mix(start.left, end.left),
            mix(start.top, end.top),
            mix(start.right, end.right),
            mix(start.bottom, end.bottom),
        )
    }

    companion object {
        const val EASE_MS = 120L
    }
}

/**
 * Live, it draws over the camera preview, or in AR the camera picture itself. On the result page it
 * fits the exact submitted photo inside the panel.
 */
class LiveOverlayView(context: Context, attrs: AttributeSet? = null) : View(context, attrs) {
    private val dp = resources.displayMetrics.density
    private val marker = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.STROKE
        strokeWidth = dp * 2.5f
        strokeCap = Paint.Cap.ROUND
        setShadowLayer(strokeWidth, 0f, 0f, Color.BLACK)
    }
    private val bracket = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp * 2.5f
        strokeCap = Paint.Cap.ROUND
        setShadowLayer(dp * 2, 0f, 0f, 0x99000000.toInt())
    }
    private val tick = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(16, 33, 26)
        style = Paint.Style.STROKE
        strokeWidth = dp * 2f
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val path = Path()
    private val badge = Paint(Paint.ANTI_ALIAS_FLAG)
    private val photo = Paint(Paint.FILTER_BITMAP_FLAG)
    private var leaves: List<VisibleLeaf> = emptyList()
    private var targets: List<VisibleLeaf> = emptyList()
    private var requested: Int? = null
    private var tapping = false
    private var live = false
    private var marks: List<LeafMark> = emptyList()
    private val ease = OutlineEase()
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

    private var safeTop = 0
    private var safeBottom = Int.MAX_VALUE

    internal fun setCameraSpace(top: Int, bottom: Int) {
        safeTop = top
        safeBottom = bottom
        invalidate()
    }

    /** The overlay and CameraX preview share bounds. AR draws a fitted bitmap in these bounds. */
    internal fun onCameraTouch(running: () -> Boolean, pinch: (Float) -> Unit, tap: (Int?, Float, Float) -> Unit) {
        val slop = ViewConfiguration.get(context).scaledTouchSlop
        val scale = ScaleGestureDetector(
            context,
            object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
                override fun onScale(detector: ScaleGestureDetector): Boolean {
                    pinch(detector.scaleFactor)
                    return true
                }
            },
        )
        scale.isQuickScaleEnabled = false
        var downX = 0f
        var downY = 0f
        setOnTouchListener { view, event ->
            if (!running()) {
                tapping = false
                return@setOnTouchListener false
            }
            scale.onTouchEvent(event)
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.x
                    downY = event.y
                    tapping = insideCamera(event)
                }
                MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_CANCEL -> tapping = false
                MotionEvent.ACTION_MOVE, MotionEvent.ACTION_UP -> {
                    val dx = event.x - downX
                    val dy = event.y - downY
                    if (!insideCamera(event) || dx * dx + dy * dy > slop * slop) tapping = false
                    if (tapping && event.actionMasked == MotionEvent.ACTION_UP) {
                        tapping = false
                        view.performClick()
                        tap(toggleTarget(event.x, event.y), event.x, event.y)
                    }
                }
            }
            true
        }
    }

    private fun insideCamera(event: MotionEvent) =
        event.x >= 0f && event.x < width && event.y >= safeTop && event.y < minOf(safeBottom, height)

    /** Hit-test all detections, including those without an outline. */
    internal fun toggleTarget(x: Float, y: Float): Int? {
        updateViewport(image)
        val hits = targets.filter {
            mapBox(it.box)
            outline.contains(x, y)
        }
        val hit = hits.firstOrNull { it.id == requested } ?: hits.minByOrNull { it.box.width * it.box.height }
        requested = hit?.id?.takeUnless { it == requested }
        // Give immediate feedback even if a tiled frame is still running on the camera worker.
        updateOutlines(targets.map { it.copy(locked = it.id == requested) })
        postInvalidateOnAnimation()
        return requested
    }

    /** One update of the scan. [bitmap] is the camera picture in AR and belongs to this view from now on. */
    internal fun showLive(frame: LiveFrame?, bitmap: Bitmap? = null, walk: ArProgress? = null) {
        live = true
        val visible = frame?.leaves.orEmpty().filter { it.box.valid }
        targets = visible
        val seen = visible.map { it.id }.toSet()
        marks = frame?.marks.orEmpty().filter { it.id !in seen }
        display(leaves, bitmap, walk)
        updateOutlines(visible)
    }

    private fun updateOutlines(visible: List<VisibleLeaf>) {
        leaves = outlined(visible, leaves.map { it.id }.toSet())
        // In AR the picture and its boxes arrive together, so an outline on its way would lag behind.
        ease.move(SystemClock.uptimeMillis(), leaves, animate = image == null && ValueAnimator.areAnimatorsEnabled())
    }

    internal fun show(next: List<VisibleLeaf>, frame: Bitmap? = null) {
        live = false
        tapping = false
        targets = emptyList()
        marks = emptyList()
        requested = null
        display(next.filter { it.box.valid }, frame, null)
    }

    private fun display(next: List<VisibleLeaf>, frame: Bitmap?, progress: ArProgress?) {
        // A hardware canvas can still be drawing the previous bitmap after an invalidate.
        image?.takeIf { it !== frame }?.let(retiredImages::add)
        image = frame
        coverage = progress
        cells = emptyList()
        leaves = next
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
        val bitmap = image
        updateViewport(bitmap)
        if (bitmap != null) {
            canvas.drawBitmap(bitmap, null, viewport, photo)
            if (cells.isNotEmpty()) drawSensitivity(canvas)
        }
        if (live) drawLive(canvas) else for (i in leaves.indices) drawLeaf(canvas, leaves[i])
    }

    private fun drawLive(canvas: Canvas) {
        val now = SystemClock.uptimeMillis()
        for (i in marks.indices) {
            val mark = marks[i]
            drawCheck(canvas, viewport.left + mark.x * viewport.width(), viewport.top + mark.y * viewport.height(), 7 * dp)
        }
        for (i in leaves.indices) {
            val leaf = leaves[i]
            mapBox(ease.at(now, leaf.id) ?: leaf.box)
            drawBrackets(canvas, outlineColor(leaf))
            if (leaf.settled) drawCheck(canvas, outline.right - 3 * dp, outline.top + 3 * dp, 9 * dp)
        }
        // Before the plant has its place in space there is nothing to walk around.
        coverage?.takeIf { it.current != null || it.covered.isNotEmpty() }?.let { drawCoverage(canvas, it) }
        if (ease.moving(now)) postInvalidateOnAnimation()
    }

    /** Only the corners, so that the leaf stays visible and nothing looks like a verdict. */
    private fun drawBrackets(canvas: Canvas, color: Int) {
        val side = minOf(outline.width(), outline.height())
        val length = (side * 0.28f).coerceIn(6 * dp, 26 * dp)
        val round = minOf(10 * dp, length * 0.8f)
        bracket.color = color
        path.rewind()
        addCorner(outline.left, outline.top, 1f, 1f, length, round)
        addCorner(outline.right, outline.top, -1f, 1f, length, round)
        addCorner(outline.left, outline.bottom, 1f, -1f, length, round)
        addCorner(outline.right, outline.bottom, -1f, -1f, length, round)
        canvas.drawPath(path, bracket)
    }

    /** [inX] and [inY] point from the corner into the outline. */
    private fun addCorner(x: Float, y: Float, inX: Float, inY: Float, length: Float, round: Float) {
        path.moveTo(x, y + inY * length)
        path.lineTo(x, y + inY * round)
        path.quadTo(x, y, x + inX * round, y)
        path.lineTo(x + inX * length, y)
    }

    private fun drawCheck(canvas: Canvas, x: Float, y: Float, radius: Float) {
        val left = x.coerceIn(radius, maxOf(radius, width - radius))
        val top = y.coerceIn(safeTop + radius, maxOf(safeTop + radius, minOf(safeBottom, height) - radius))
        badge.color = Color.WHITE
        canvas.drawCircle(left, top, radius, badge)
        path.rewind()
        path.moveTo(left - radius * 0.42f, top + radius * 0.02f)
        path.lineTo(left - radius * 0.1f, top + radius * 0.36f)
        path.lineTo(left + radius * 0.46f, top - radius * 0.32f)
        canvas.drawPath(path, tick)
    }

    private fun updateViewport(bitmap: Bitmap?) {
        viewport.set(0f, 0f, width.toFloat(), height.toFloat())
        if (bitmap != null) {
            val scale = minOf(viewport.width() / bitmap.width, viewport.height() / bitmap.height)
            viewport.inset((width - scale * bitmap.width) / 2f, (height - scale * bitmap.height) / 2f)
        }
    }

    private fun recycleRetiredImages() {
        for (i in retiredImages.indices) {
            val bitmap = retiredImages[i]
            if (!bitmap.isRecycled) bitmap.recycle()
        }
        retiredImages.clear()
    }

    private fun drawSensitivity(canvas: Canvas) {
        for (i in cells.indices) {
            val cell = cells[i]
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
        val y = safeTop + 40 * dp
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

    private fun mapBox(box: Box) {
        outline.set(
            viewport.left + box.left * viewport.width(),
            viewport.top + box.top * viewport.height(),
            viewport.left + box.right * viewport.width(),
            viewport.top + box.bottom * viewport.height(),
        )
    }

    private fun drawLeaf(canvas: Canvas, leaf: VisibleLeaf) {
        mapBox(leaf.box)
        marker.color = when (leaf.state) {
            LeafState.SCANNING -> Color.rgb(190, 203, 198)
            LeafState.SEEN -> Color.WHITE
            LeafState.UNSURE -> Color.rgb(255, 202, 106)
            LeafState.HEALTHY -> Color.rgb(130, 241, 174)
            LeafState.DISEASED -> Color.rgb(255, 116, 113)
        }
        canvas.drawRoundRect(outline, dp * 10, dp * 10, marker)
    }
}
