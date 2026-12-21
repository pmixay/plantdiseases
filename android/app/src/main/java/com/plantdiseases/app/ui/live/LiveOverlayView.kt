package com.plantdiseases.app.ui.live

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.os.SystemClock
import android.util.AttributeSet
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.widget.Toast
import com.plantdiseases.app.R
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.LeafState
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.ScanType
import com.plantdiseases.app.util.live.SensitivityCell
import com.plantdiseases.app.util.live.VisibleLeaf

/** Keep the full detection list for camera metering. Limit only the outlines painted in sample mode. */
internal fun sampleOutlines(leaves: List<VisibleLeaf>, callouts: List<LeafCallout> = emptyList()): List<VisibleLeaf> {
    val result = ArrayList<VisibleLeaf>(8)
    leaves.firstOrNull { it.locked }?.let { result.add(it) }
    for (callout in callouts) if (callout.leaf !in result) result.add(callout.leaf)
    for (leaf in leaves) {
        if ((leaf.checking || leaf.flagged) && leaf !in result) result.add(leaf)
        if (result.size == 8) return result
    }
    for (leaf in leaves) {
        if (leaf.sampled && leaf !in result) result.add(leaf)
        if (result.size == 8) break
    }
    return result
}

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
    private val liveMarker = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.STROKE
        strokeWidth = dp * 1.25f
        setShadowLayer(dp, 0f, 0f, Color.BLACK)
    }
    private val badge = Paint(Paint.ANTI_ALIAS_FLAG)
    private val photo = Paint(Paint.FILTER_BITMAP_FLAG)
    private var leaves: List<VisibleLeaf> = emptyList()
    private var targets: List<VisibleLeaf> = emptyList()
    private var requested: Int? = null
    private var tapping = false
    private var sampling = false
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

    private val ring = RectF()
    private var safeTop = 0
    private var safeBottom = Int.MAX_VALUE
    private var selector: LiveCallouts? = null
    private var pills: CameraPills? = null
    private var callouts: List<LeafCallout> = emptyList()
    private var edge: CameraLabel? = null

    internal fun setCameraSpace(top: Int, bottom: Int) {
        safeTop = top
        safeBottom = bottom
        invalidate()
    }

    /** The overlay and CameraX preview share bounds. AR draws a fitted bitmap in these bounds. */
    internal fun onCameraTap(running: () -> Boolean, tap: (Int?, Float, Float) -> Unit) {
        val slop = ViewConfiguration.get(context).scaledTouchSlop
        var downX = 0f
        var downY = 0f
        setOnTouchListener { view, event ->
            if (!running()) {
                tapping = false
                return@setOnTouchListener false
            }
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

    /** Hit-test all detections, including those omitted by the eight-outline drawing cap. */
    internal fun toggleTarget(x: Float, y: Float): Int? {
        updateViewport(image)
        val hits = targets.filter {
            mapLeaf(it)
            outline.contains(x, y)
        }
        val hit = hits.firstOrNull { it.id == requested } ?: hits.minByOrNull { it.box.width * it.box.height }
        requested = hit?.id?.takeUnless { it == requested }
        // Give immediate feedback even if a tiled frame is still running on the camera worker.
        val selected = targets.map { it.copy(locked = it.id == requested) }
        updateOutlines(selected)
        postInvalidateOnAnimation()
        return requested
    }

    internal fun showLive(frame: LiveFrame?, bitmap: Bitmap? = null, progress: ArProgress? = null) {
        if (selector == null) selector = LiveCallouts()
        if (pills == null) pills = CameraPills(resources)
        val visible = frame?.leaves.orEmpty().filter { it.box.valid }
        targets = visible
        if (frame?.justCaptured == true) {
            performHapticFeedback(HapticFeedbackConstants.CONFIRM)
            Toast.makeText(context, R.string.live_scan_captured, Toast.LENGTH_SHORT).show()
        }
        sampling = frame?.scanType == ScanType.SAMPLE
        updateViewport(bitmap)
        updateOutlines(visible)
        edge = edgeLabel(frame?.hint, progress)
        display(leaves, bitmap, progress)
    }

    private fun updateOutlines(visible: List<VisibleLeaf>) {
        val active = selector ?: return
        val inView = visible.filter {
            mapLeaf(it)
            outline.bottom > safeTop && outline.top < safeBottom
        }
        callouts = active.select(inView, sampling, SystemClock.elapsedRealtime())
        leaves = if (sampling) sampleOutlines(visible, callouts) else visible
    }

    internal fun show(next: List<VisibleLeaf>, frame: Bitmap? = null, progress: ArProgress? = null) {
        tapping = false
        targets = emptyList()
        requested = null
        selector = null
        callouts = emptyList()
        edge = null
        display(next.filter { it.box.valid }, frame, progress)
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
        if (coverage?.needsAnchor == true || (leaves.isEmpty() && bitmap == null)) drawReticle(canvas)
        for (i in leaves.indices) drawLeaf(canvas, leaves[i])
        val progress = coverage?.takeUnless { it.needsAnchor }
        if (progress != null) drawCoverage(canvas, progress)
        if (selector != null) drawCallouts(canvas, if (progress != null) ring else null)
    }

    private fun updateViewport(bitmap: Bitmap?) {
        viewport.set(0f, 0f, width.toFloat(), height.toFloat())
        if (bitmap != null) {
            val scale = minOf(viewport.width() / bitmap.width, viewport.height() / bitmap.height)
            viewport.inset((width - scale * bitmap.width) / 2f, (height - scale * bitmap.height) / 2f)
        }
    }

    private fun drawCallouts(canvas: Canvas, coverageRing: RectF?) {
        val painter = pills ?: return
        painter.begin(viewport, safeTop, safeBottom, coverageRing)
        edge?.let { painter.placeEdge(it) }
        for (i in callouts.indices) {
            val callout = callouts[i]
            mapLeaf(callout.leaf)
            val pill = painter.placeLeaf(callout.label, outline) ?: continue
            painter.connect(canvas, pill, outline)
        }
        painter.draw(canvas)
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
        val y = 116 * dp
        ring.set(x - 34 * dp, y - 34 * dp, x + 34 * dp, y + 34 * dp)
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

    private fun mapLeaf(leaf: VisibleLeaf) {
        val box = leaf.box
        outline.set(
            viewport.left + box.left * viewport.width(),
            viewport.top + box.top * viewport.height(),
            viewport.left + box.right * viewport.width(),
            viewport.top + box.bottom * viewport.height(),
        )
    }

    private fun drawLeaf(canvas: Canvas, leaf: VisibleLeaf) {
        mapLeaf(leaf)
        if (selector != null) {
            liveMarker.color = if (leaf.locked) Color.rgb(98, 220, 255) else Color.WHITE
            liveMarker.strokeWidth = dp * if (leaf.locked) 3.5f else 1.25f
            canvas.drawRoundRect(outline, dp * 10, dp * 10, liveMarker)
            return
        }
        marker.color = when (leaf.state) {
            LeafState.SCANNING -> Color.rgb(190, 203, 198)
            LeafState.SEEN -> Color.WHITE
            LeafState.UNSURE -> Color.rgb(255, 202, 106)
            LeafState.HEALTHY -> Color.rgb(130, 241, 174)
            LeafState.DISEASED -> Color.rgb(255, 116, 113)
        }
        canvas.drawRoundRect(outline, dp * 10, dp * 10, marker)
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
