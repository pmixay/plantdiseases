package com.plantdiseases.app.ui.live

import com.plantdiseases.app.util.live.BoxMotion
import com.plantdiseases.app.util.live.VisibleLeaf

/**
 * One outline on screen. It always moves with the camera. A new detection only changes where it is
 * on the leaf, and that difference is taken back over [EASE_MS] instead of in one jump.
 */
internal class OverlayLeaf(first: VisibleLeaf, private val bornAt: Long) {
    var leaf = first
        private set

    /** Left, top, right and bottom in parts of the view, as of the last [place]. */
    val shown = FloatArray(4)
    var inView = false
        private set
    private val lag = FloatArray(4)
    private var lagAt = 0L
    private var goneAt = PRESENT
    private var collectedAt = 0L

    val present get() = goneAt == PRESENT

    /** Works out where the outline is now. False when it is out of view. */
    fun place(motion: BoxMotion, now: Long): Boolean {
        val box = motion.project(leaf)
        inView = box != null
        if (box == null) return false
        val rest = 1f - ((now - lagAt) / EASE_MS).coerceIn(0f, 1f)
        val part = rest * rest
        shown[0] = box.left + lag[0] * part
        shown[1] = box.top + lag[1] * part
        shown[2] = box.right + lag[2] * part
        shown[3] = box.bottom + lag[3] * part
        return true
    }

    fun follow(next: VisibleLeaf, motion: BoxMotion, now: Long) {
        val wasInView = place(motion, now)
        if ((next.collected && !leaf.collected) || next.sides > leaf.sides) collectedAt = now
        leaf = next
        goneAt = PRESENT
        val box = if (wasInView) motion.project(next) else null
        if (box == null) {
            lag.fill(0f)
            return
        }
        lag[0] = shown[0] - box.left
        lag[1] = shown[1] - box.top
        lag[2] = shown[2] - box.right
        lag[3] = shown[3] - box.bottom
        lagAt = now
    }

    fun leave(now: Long) {
        if (present) goneAt = now
    }

    fun gone(now: Long) = !present && now - goneAt >= FADE_MS

    fun alpha(now: Long): Float {
        val entered = ((now - bornAt) / EASE_MS).coerceIn(0f, 1f)
        return if (present) entered else entered * (1f - (now - goneAt) / FADE_MS).coerceIn(0f, 1f)
    }

    /** The size of the check mark. It pops when the leaf is collected and with every further side. */
    fun checkScale(now: Long): Float = popScale((now - collectedAt) / POP_MS)

    fun contains(x: Float, y: Float, slopX: Float, slopY: Float) = inView &&
        x >= shown[0] - slopX &&
        x <= shown[2] + slopX &&
        y >= shown[1] - slopY &&
        y <= shown[3] + slopY

    val area get() = (shown[2] - shown[0]) * (shown[3] - shown[1])

    private companion object {
        const val PRESENT = -1L
        const val EASE_MS = 80f
        const val FADE_MS = 150f
        const val POP_MS = 240f
    }
}

/** From nothing to a little over the full size and back to it. */
internal fun popScale(progress: Float): Float {
    if (progress >= 1f) return 1f
    val left = progress.coerceAtLeast(0f) - 1f
    return 1f + 2.7f * left * left * left + 1.7f * left * left
}

/** All outlines on screen, including the ones that are fading out. Main thread only. */
internal class OverlayLeaves {
    private val items = ArrayList<OverlayLeaf>()

    val size get() = items.size

    operator fun get(index: Int) = items[index]

    fun update(leaves: List<VisibleLeaf>, motion: BoxMotion, now: Long) {
        for (item in items) if (leaves.none { it.id == item.leaf.id }) item.leave(now)
        for (leaf in leaves) {
            val known = items.firstOrNull { it.leaf.id == leaf.id }
            if (known != null) {
                known.follow(leaf, motion, now)
            } else {
                items.add(OverlayLeaf(leaf, now).also { it.place(motion, now) })
            }
        }
    }

    /** Called for every drawn frame, so without an iterator. */
    fun prune(now: Long) {
        for (index in items.indices.reversed()) if (items[index].gone(now)) items.removeAt(index)
    }

    /**
     * The leaf under a finger, where it is drawn now. The one tapped before wins, so that a second
     * tap releases it, then the smallest. A finger is less exact than an outline, hence the slop.
     */
    fun hit(x: Float, y: Float, slopX: Float, slopY: Float, tapped: Int?): Int? {
        val hits = items.filter { it.present && it.contains(x, y, 0f, 0f) }
            .ifEmpty { items.filter { it.present && it.contains(x, y, slopX, slopY) } }
        return (hits.firstOrNull { it.leaf.id == tapped } ?: hits.minByOrNull { it.area })?.leaf?.id
    }

    fun clear() = items.clear()
}
