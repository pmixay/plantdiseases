package com.plantdiseases.app.util.live

/** One detector update as the plan sees it. Counts are leaves on screen together, never track ids. */
internal data class PlanUpdate(
    val now: Long,
    /** Leaves in view, whole or cut by the edge. */
    val visible: Int,
    /** Whole leaves in view that were seen more than once, collected or not. */
    val counted: Int,
    /** Of [counted], the ones not collected yet. */
    val open: Int,
    /** All leaves collected in this pass. */
    val collected: Int,
    /** Another leaf is in view that cannot be taken yet: cut by the edge or seen only once. */
    val rest: Boolean = false,
    /** A leaf came into view for the first time. */
    val appeared: Boolean = false,
    /** A leaf was collected in this update, or another side of one. */
    val gained: Boolean = false,
    /** Collected leaves that still need a photo from another side. */
    val partial: Int = 0,
    /** Whole leaves in view that nobody has looked at. One of them may be sick. */
    val unseen: Int = 0,
    /** A tapped leaf is in view and not collected yet. */
    val tapped: Boolean = false,
    /** AR only: the direction the camera looks from. */
    val direction: Int? = null,
    /** Another number means that the directions so far belong to another centre. */
    val circle: Int = 0,
    val ar: Boolean = false,
)

/**
 * How many leaves to wait for, and when the pass is done. The goal is what can be sent: the leaves
 * seen together, at most eight, each of them from every side it needs. A leaf that cannot be
 * photographed, or not from another side, stops holding the pass back after a while. Below the
 * smallest count a pass never ends by itself, and the button is there for that.
 */
internal class ScanPlan {
    private data class Count(val time: Long, val leaves: Int)

    private val peaks = ArrayDeque<Count>()
    private val directions = mutableSetOf<Int>()
    private var most = 0
    private var firstAt: Long? = null
    private var newAt = 0L

    /** The last leaf of the goal was collected and no other leaf came into view since. */
    private var reached = false
    private var seenAt: Long? = null
    private var updatedAt: Long? = null
    private var ar = false
    private var circle = 0

    /** The person stays on one side of the plant. Take what this side offers. */
    private var stays = false

    var goal = 0
        private set
    var complete = false
        private set

    /** Time spent looking at leaves since the last collected leaf, side or new direction. */
    var idleMs = 0L
        private set

    /**
     * Places still free now. A large plant in AR should be seen from several directions, so the
     * first ones cannot fill every place.
     */
    fun room(collected: Int): Int {
        val limit = when {
            around -> MAX_LEAVES
            directions.size == DIRECTIONS - 1 -> 6
            else -> 4
        }
        return (limit - collected).coerceAtLeast(0)
    }

    /** All places of this direction are taken. Only a step to the side helps. */
    fun wantsMove(collected: Int) = !around && room(collected) == 0

    private val around get() = !ar || stays || goal < MAX_LEAVES || directions.size >= DIRECTIONS

    fun update(next: PlanUpdate) {
        val now = next.now
        val step = updatedAt?.let { (now - it).coerceIn(0L, MAX_STEP_MS) } ?: 0L
        updatedAt = now
        ar = ar || next.ar
        if (next.circle != circle) {
            circle = next.circle
            directions.clear()
            stays = false
            idleMs = 0L
        }
        val returned = next.visible > 0 && seenAt.let { it == null || now - it >= GONE_MS }
        if (next.visible > 0) {
            idleMs = if (seenAt.let { it != null && now - it >= FORGET_MS }) 0L else idleMs + step
            seenAt = now
            if (firstAt == null) firstAt = now
        }
        val turned = next.direction != null && next.visible > 0 && directions.add(next.direction)
        val progress = next.gained || (turned && next.collected > 0)
        if (progress) idleMs = 0L
        if (progress || next.appeared || returned) newAt = now
        count(next)
        if (idleMs >= STAY_MS && wantsMove(next.collected)) stays = true
        if (!complete) complete = next.visible > 0 && next.collected > 0 && done(next, progress)
    }

    private fun count(next: PlanUpdate) {
        while (peaks.isNotEmpty() && next.now - peaks.first().time >= WINDOW_MS) peaks.removeFirst()
        // A leaf that waits to be collected always has a free place, also when the others are out of view.
        val waiting = if (next.open > 0) next.collected + 1 else minOf(next.visible, 1)
        val seen = maxOf(next.counted, waiting)
        while (peaks.isNotEmpty() && peaks.last().leaves <= seen) peaks.removeLast()
        peaks.addLast(Count(next.now, seen))
        most = maxOf(most, next.counted)
        goal = maxOf(peaks.first().leaves, next.collected, floor()).coerceAtMost(MAX_LEAVES)
    }

    /** A plant with three or more leaves is never judged on one or two of them by itself. */
    private fun floor() = if (most >= FEW_LEAVES) FEW_LEAVES else minOf(most, 1)

    private fun done(next: PlanUpdate, progress: Boolean): Boolean {
        val full = next.collected == MAX_LEAVES
        val open = !full && next.open > 0
        reached = full || (next.collected >= goal && !open && !next.rest && (reached || progress))
        // The first leaves can come into view one by one, so a small goal needs a moment to settle.
        val settled = full || firstAt.let { it != null && next.now - it >= WINDOW_MS }
        val patience = if (next.tapped) TAPPED_PATIENCE_MS else PATIENCE_MS
        return when {
            next.collected < floor() -> false
            // Nothing came of the last seconds. Whatever is still open does not count any more.
            idleMs >= patience -> true
            !around || open || next.partial > 0 || next.unseen > 0 -> false
            // With one or two leaves the person is probably on the way to the next one.
            reached && settled && goal >= FEW_LEAVES -> true
            else -> next.now - newAt >= QUIET_MS
        }
    }

    companion object {
        const val MAX_LEAVES = LiveCandidates.MAX_PHOTOS

        /** Directions of twelve around the plant that a large plant needs in AR. */
        const val DIRECTIONS = 3
        const val QUIET_MS = 4_000L
        const val PATIENCE_MS = 10_000L
        const val TAPPED_PATIENCE_MS = 25_000L
        const val STAY_MS = 6_000L
        private const val WINDOW_MS = 3_000L
        private const val FEW_LEAVES = 3
        private const val GONE_MS = 600L
        private const val FORGET_MS = 2_000L
        private const val MAX_STEP_MS = 500L
    }
}

/**
 * Spreads the photos over a large plant as it is on screen now: at most four from one third while
 * another third still shows a leaf that can be taken. Nobody waits by the clock. [waiting] are the
 * leaves in view with nothing against them.
 */
internal class LeafSpread(boxes: Map<Int, Box>, collected: Set<Int>, waiting: Set<Int>) {
    private val thirds = split(boxes)
    private val taken = IntArray(THIRDS)
    private val open = waiting.toMutableSet()

    init {
        for (id in collected) taken[thirds.getValue(id)]++
    }

    /** This leaf should let the other thirds go first. */
    fun waits(id: Int): Boolean {
        val own = thirds.getValue(id)
        val othersWait = open.any { other ->
            val third = thirds.getValue(other)
            third != own && taken[third] < MAX_PER_THIRD
        }
        return othersWait && taken[own] >= MAX_PER_THIRD
    }

    /** The leaf had its turn. */
    fun tried(id: Int, collected: Boolean) {
        open.remove(id)
        if (collected) taken[thirds.getValue(id)]++
    }

    internal companion object {
        const val MAX_PER_THIRD = 4
        private const val THIRDS = 3
        private const val MIN_SPAN = 0.05f

        /** The third of the plant each leaf is in, from the top. A flat row is split from the left. */
        fun split(boxes: Map<Int, Box>): Map<Int, Int> {
            if (boxes.isEmpty()) return emptyMap()
            val top = boxes.values.minOf { it.centerY }
            val height = boxes.values.maxOf { it.centerY } - top
            val left = boxes.values.minOf { it.centerX }
            val width = boxes.values.maxOf { it.centerX } - left
            return boxes.mapValues { (_, box) ->
                when {
                    height >= MIN_SPAN -> third(box.centerY - top, height)
                    width >= MIN_SPAN -> third(box.centerX - left, width)
                    else -> 0
                }
            }
        }

        private fun third(offset: Float, span: Float) = (THIRDS * offset / span).toInt().coerceIn(0, THIRDS - 1)
    }
}
