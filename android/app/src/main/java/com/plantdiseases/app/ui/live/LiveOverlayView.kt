package com.plantdiseases.app.ui.live

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.os.SystemClock
import android.util.AttributeSet
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.ViewConfiguration
import com.plantdiseases.app.R
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.BoxMotion
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.ScanPlan
import kotlin.math.cos
import kotlin.math.sin

/**
 * Everything drawn on the camera picture: thin outlines, blue for a tapped leaf, a ring that fills
 * with every side a collected leaf is photographed from, then a check mark, and one short label. It has the same bounds as the picture in both modes and asks
 * where every leaf is on each drawn frame, so outlines move with the camera and not with the
 * detector. Colours never say anything about a leaf's health.
 */
class LiveOverlayView(context: Context, attrs: AttributeSet? = null) : View(context, attrs) {
    private val dp = resources.displayMetrics.density
    private val accent = context.getColor(R.color.live_accent)
    private val dark = context.getColor(R.color.live_ink)
    private val blue = context.getColor(R.color.live_tapped)

    /** Under every light line, so that it stays visible on a bright leaf. */
    private val shade = stroke(3.5f, Color.BLACK)
    private val line = stroke(1.5f, Color.WHITE)
    private val tapLine = stroke(3f, blue)
    private val disc = Paint(Paint.ANTI_ALIAS_FLAG)
    private val tick = stroke(2.5f, dark)
    private val arc = stroke(3.5f, Color.WHITE)
    private val pills = CameraPills(context)
    private val outline = RectF()
    private val space = RectF()
    private val corners = FloatArray(CORNERS * 8)
    private val leaves = OverlayLeaves()

    private var motion: () -> BoxMotion = { BoxMotion { it.box } }
    private var marks: () -> List<Pair<Float, Float>> = { emptyList() }
    private var onTap: (Int?, Float, Float) -> Unit = { _, _, _ -> }
    private var onZoom: (Float) -> Unit = {}

    private var live = false
    private var frozen = false
    private var goal = 0
    private var sides = 1
    private var progress: ArProgress? = null
    private var firstDirection: Int? = null

    /** The last time a leaf was on screen. */
    private var seenAt = 0L

    /** The tapped leaf. It answers at once, before the worker has seen the tap. */
    private var tapped: Int? = null
    private var tapAt = 0L
    private var tapX = 0f
    private var tapY = 0f
    private val slop = ViewConfiguration.get(context).scaledTouchSlop
    private var downX = 0f
    private var downY = 0f
    private var tapping = false
    private val pinch = ScaleGestureDetector(
        context,
        object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
            override fun onScale(detector: ScaleGestureDetector): Boolean {
                onZoom(detector.scaleFactor)
                return true
            }
        },
    ).apply { isQuickScaleEnabled = false }

    /** [motion] and [marks] are asked on every drawn frame and must not wait for anything. */
    internal fun connect(
        motion: () -> BoxMotion,
        marks: () -> List<Pair<Float, Float>>,
        onTap: (Int?, Float, Float) -> Unit,
        onZoom: (Float) -> Unit,
    ) {
        this.motion = motion
        this.marks = marks
        this.onTap = onTap
        this.onZoom = onZoom
    }

    /** The part of the picture between the top bar and the panel, where labels can be read. */
    internal fun setCameraSpace(top: Int, bottom: Int) {
        space.set(0f, top.toFloat(), width.toFloat(), maxOf(top, bottom).toFloat())
        space.inset(8 * dp, 8 * dp)
        val half = minOf(space.width() * 0.32f, space.height() * 0.3f)
        val arm = half * 0.28f
        for (corner in 0 until CORNERS) {
            val sideX = if (corner % 2 == 0) -1 else 1
            val sideY = if (corner < 2) -1 else 1
            val x = space.centerX() + sideX * half
            val y = space.centerY() + sideY * half
            val at = corner * 8
            corners[at] = x - sideX * arm
            corners[at + 1] = y
            corners[at + 2] = x
            corners[at + 3] = y
            corners[at + 4] = x
            corners[at + 5] = y
            corners[at + 6] = x
            corners[at + 7] = y - sideY * arm
        }
        invalidate()
    }

    internal fun start() {
        clear()
        live = true
        seenAt = SystemClock.uptimeMillis()
        postInvalidateOnAnimation()
    }

    /** The pass is over. The last picture stays until the next screen opens. */
    internal fun freeze() {
        live = false
        frozen = true
    }

    internal fun clear() {
        live = false
        frozen = false
        tapping = false
        tapped = null
        tapAt = 0L
        goal = 0
        progress = null
        firstDirection = null
        leaves.clear()
        invalidate()
    }

    internal fun showLive(frame: LiveFrame) {
        if (!live) return
        val now = SystemClock.uptimeMillis()
        leaves.update(frame.leaves, motion(), now)
        goal = frame.goal
        sides = frame.sides
        // The worker answers a tap with the next image. Until then its frames still name the old leaf.
        if (now - tapAt >= TAP_ANSWER_MS) tapped = frame.lockedId
    }

    internal fun showDirections(next: ArProgress) {
        progress = next
        // A new centre is a new circle, and it starts where the person stands.
        firstDirection = if (next.needsAnchor) null else firstDirection ?: next.current
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!live) return false
        pinch.onTouchEvent(event)
        val dx = event.x - downX
        val dy = event.y - downY
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                downX = event.x
                downY = event.y
                tapping = true
            }
            MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_CANCEL -> tapping = false
            MotionEvent.ACTION_MOVE -> if (dx * dx + dy * dy > slop * slop) tapping = false
            MotionEvent.ACTION_UP -> if (tapping) {
                tapping = false
                performClick()
                tap(event.x, event.y)
            }
        }
        return true
    }

    /** A leaf is selected or released. A tap next to all leaves releases too and only sets the focus. */
    internal fun tap(x: Float, y: Float) {
        if (width == 0 || height == 0) return
        val reach = TAP_REACH_DP * dp
        val hit = leaves.hit(x / width, y / height, reach / width, reach / height, tapped)
        tapped = hit.takeUnless { it == tapped }
        tapAt = SystemClock.uptimeMillis()
        tapX = x
        tapY = y
        onTap(tapped, x, y)
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (!live && !frozen) return
        val now = SystemClock.uptimeMillis()
        if (live) {
            leaves.prune(now)
            val current = motion()
            for (i in 0 until leaves.size) leaves[i].place(current, now)
        }
        if (leaves.size > 0) seenAt = now
        drawFinder(canvas, now)
        for (i in 0 until leaves.size) if (leaves[i].inView) drawOutline(canvas, leaves[i], now)
        for (i in 0 until leaves.size) if (leaves[i].inView && leaves[i].leaf.collected) drawCheck(canvas, leaves[i], now)
        drawMarks(canvas)
        drawDirections(canvas)
        for (i in 0 until leaves.size) if (leaves[i].inView) drawPill(canvas, leaves[i], now)
        drawTap(canvas, now)
        if (live) postInvalidateOnAnimation()
    }

    private fun map(item: OverlayLeaf) {
        val box = item.shown
        outline.set(box[0] * width, box[1] * height, box[2] * width, box[3] * height)
    }

    private fun drawOutline(canvas: Canvas, item: OverlayLeaf, now: Long) {
        map(item)
        val alpha = item.alpha(now)
        val radius = minOf(12 * dp, outline.width() / 3, outline.height() / 3)
        val selected = item.leaf.id == tapped
        shade.alpha = (alpha * 70).toInt()
        canvas.drawRoundRect(outline, radius, radius, shade)
        val paint = if (selected) tapLine else line
        // A leaf with a check mark is done, and that is enough, so the outline steps back.
        val done = item.leaf.collected && !item.leaf.partial
        paint.alpha = (alpha * if (done && !selected) 120 else 255).toInt()
        canvas.drawRoundRect(outline, radius, radius, paint)
    }

    private fun drawCheck(canvas: Canvas, item: OverlayLeaf, now: Long) {
        map(item)
        val size = minOf(CHECK_DP * dp, outline.width() / 3, outline.height() / 3) * item.checkScale(now)
        if (item.leaf.partial) {
            drawSides(canvas, outline.centerX(), outline.centerY(), size, item.alpha(now), item.leaf.sides)
        } else {
            drawCheck(canvas, outline.centerX(), outline.centerY(), size, item.alpha(now))
        }
    }

    /** One part of the ring for each side, filled for the [taken] ones. */
    private fun drawSides(canvas: Canvas, x: Float, y: Float, radius: Float, alpha: Float, taken: Int) {
        disc.color = dark
        disc.alpha = (alpha * 200).toInt()
        canvas.drawCircle(x, y, radius, disc)
        val reach = radius * 0.6f
        val sweep = 360f / sides
        arc.strokeWidth = radius * 0.28f
        for (side in 0 until sides) {
            arc.color = if (side < taken) accent else FAINT
            arc.alpha = (arc.alpha * alpha).toInt()
            val start = side * sweep - 90f + SIDE_GAP / 2
            canvas.drawArc(x - reach, y - reach, x + reach, y + reach, start, sweep - SIDE_GAP, false, arc)
        }
    }

    private fun drawCheck(canvas: Canvas, x: Float, y: Float, radius: Float, alpha: Float) {
        disc.color = Color.WHITE
        disc.alpha = (alpha * 240).toInt()
        canvas.drawCircle(x, y, radius, disc)
        tick.strokeWidth = radius * 0.24f
        tick.alpha = (alpha * 255).toInt()
        canvas.drawLine(x - radius * 0.42f, y + radius * 0.04f, x - radius * 0.1f, y + radius * 0.36f, tick)
        canvas.drawLine(x - radius * 0.1f, y + radius * 0.36f, x + radius * 0.44f, y - radius * 0.3f, tick)
    }

    /** AR only: the places of collected leaves that have no outline now. */
    private fun drawMarks(canvas: Canvas) {
        if (!live || progress == null) return
        val places = marks()
        for (i in places.indices) {
            val place = places[i]
            drawCheck(canvas, place.first * width, place.second * height, MARK_DP * dp, MARK_ALPHA)
        }
    }

    /**
     * A map of the plant from above. The person starts at the bottom, and the dot walks with them.
     * Only a large plant needs several directions, so a small one shows no ring.
     */
    private fun drawDirections(canvas: Canvas) {
        val around = progress ?: return
        val first = firstDirection
        if (first == null || around.needsAnchor || goal < ScanPlan.MAX_LEAVES) return
        val radius = RING_DP * dp
        val x = space.right - radius - 8 * dp
        val y = space.top + radius + 8 * dp
        disc.color = dark
        disc.alpha = 200
        canvas.drawCircle(x, y, radius + 8 * dp, disc)
        val sweep = 360f / around.total
        arc.strokeWidth = 3.5f * dp
        for (direction in 0 until around.total) {
            arc.color = when (direction) {
                in around.covered -> accent
                around.target -> Color.WHITE
                else -> FAINT
            }
            val start = 90f + (direction - first) * sweep - sweep / 2 + 4f
            canvas.drawArc(x - radius, y - radius, x + radius, y + radius, start, sweep - 8f, false, arc)
        }
        val current = around.current ?: return
        val angle = Math.toRadians(90.0 + (current - first) * sweep)
        disc.color = Color.WHITE
        val reach = radius * 0.55f
        canvas.drawCircle(x + reach * cos(angle).toFloat(), y + reach * sin(angle).toFloat(), 4 * dp, disc)
    }

    private fun drawPill(canvas: Canvas, item: OverlayLeaf, now: Long) {
        val hint = item.leaf.hint
        if (hint == null || !item.leaf.primary || !item.present) return
        map(item)
        pills.draw(canvas, hint, outline, space, item.alpha(now))
    }

    /** Where to hold the plant, only while there is nothing to outline. */
    private fun drawFinder(canvas: Canvas, now: Long) {
        val part = ((now - seenAt - FINDER_DELAY_MS) / FINDER_FADE_MS).coerceIn(0f, 1f)
        if (part == 0f || frozen) return
        shade.alpha = (part * 70).toInt()
        canvas.drawLines(corners, shade)
        line.alpha = (part * 220).toInt()
        canvas.drawLines(corners, line)
    }

    private fun drawTap(canvas: Canvas, now: Long) {
        val part = (now - tapAt) / TAP_SHOWN_MS
        if (tapAt == 0L || part >= 1f) return
        tapLine.alpha = ((1f - part) * 255).toInt()
        canvas.drawCircle(tapX, tapY, (34 - 10 * part) * dp, tapLine)
    }

    private fun stroke(width: Float, ink: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeWidth = width * dp
        color = ink
    }

    private companion object {
        const val CORNERS = 4
        const val CHECK_DP = 13f

        /** Degrees between two parts of the ring. Their round ends take some of it. */
        const val SIDE_GAP = 46f
        const val MARK_DP = 9f
        const val MARK_ALPHA = 0.75f
        const val RING_DP = 22f
        const val FAINT = 0x4DFFFFFF
        const val TAP_REACH_DP = 14f
        const val TAP_ANSWER_MS = 800L
        const val TAP_SHOWN_MS = 350f
        const val FINDER_DELAY_MS = 500L
        const val FINDER_FADE_MS = 250f
    }
}
