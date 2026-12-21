package com.plantdiseases.app.ui.live

import com.plantdiseases.app.R
import com.plantdiseases.app.util.live.ArDirection
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.VisibleLeaf

internal enum class Edge { TOP, BOTTOM, LEFT, RIGHT }

internal enum class CameraLabel(val text: Int, val edge: Edge? = null) {
    CLOSER(R.string.live_pill_closer),
    STILL(R.string.live_pill_still),
    FIT(R.string.live_pill_fit),
    LOCKED(R.string.live_pill_locked),
    CAPTURED(R.string.live_pill_captured),
    DARK(R.string.live_pill_dark),
    GLARE(R.string.live_pill_glare),
    TURN(R.string.live_pill_turn),
    CHECK(R.string.live_pill_check),
    ANGLE(R.string.live_pill_angle),
    CHECKED(R.string.live_pill_checked),
    UPPER(R.string.live_edge_upper, Edge.TOP),
    MIDDLE(R.string.live_edge_middle, Edge.LEFT),
    LOWER(R.string.live_edge_lower, Edge.BOTTOM),
    LEFT(R.string.live_edge_left, Edge.LEFT),
    RIGHT(R.string.live_edge_right, Edge.RIGHT),
    NEWEST(R.string.live_edge_newest, Edge.TOP),
    MORE(R.string.live_edge_more, Edge.BOTTOM),
    AROUND(R.string.live_edge_around, Edge.BOTTOM),
    MOVE_LEFT(R.string.live_edge_move_left, Edge.LEFT),
    MOVE_RIGHT(R.string.live_edge_move_right, Edge.RIGHT),
    HIGHER(R.string.live_scan_higher, Edge.TOP),
    LOWER_CAMERA(R.string.live_scan_lower, Edge.BOTTOM),
}

internal fun leafLabel(leaf: VisibleLeaf): CameraLabel = when {
    leaf.locked && leaf.captured -> CameraLabel.CAPTURED
    leaf.hint == Hint.FIT_LEAF -> CameraLabel.FIT
    leaf.locked && (leaf.hint == null || leaf.hint == Hint.KEEP_GOING) -> CameraLabel.LOCKED
    leaf.finished -> CameraLabel.CHECKED
    leaf.hint == Hint.CLOSER -> CameraLabel.CLOSER
    leaf.hint == Hint.HOLD_STILL || leaf.hint == Hint.HOLD_LEAF -> CameraLabel.STILL
    leaf.hint == Hint.MORE_LIGHT -> CameraLabel.DARK
    leaf.hint == Hint.REDUCE_GLARE -> CameraLabel.GLARE
    leaf.hint == Hint.SHOW_UNDERSIDE -> CameraLabel.TURN
    leaf.flagged -> CameraLabel.CHECK
    else -> CameraLabel.ANGLE
}

/** Use the guide's screen direction, never infer an AR turn from sector numbers. */
internal fun edgeLabel(hint: Hint?, progress: ArProgress?): CameraLabel? = when (hint) {
    Hint.SHOW_UPPER -> CameraLabel.UPPER
    Hint.SHOW_MIDDLE -> CameraLabel.MIDDLE
    Hint.SHOW_LOWER, Hint.SHOW_OLDER_LEAVES -> CameraLabel.LOWER
    Hint.SHOW_LEFT -> CameraLabel.LEFT
    Hint.SHOW_RIGHT -> CameraLabel.RIGHT
    Hint.SHOW_NEWEST_LEAVES -> CameraLabel.NEWEST
    Hint.SHOW_MORE -> CameraLabel.MORE
    else -> when {
        progress?.sufficient == true && hint != Hint.MOVE_AROUND -> null
        progress?.direction == ArDirection.LEFT -> CameraLabel.MOVE_LEFT
        progress?.direction == ArDirection.RIGHT -> CameraLabel.MOVE_RIGHT
        progress?.direction == ArDirection.HIGHER -> CameraLabel.HIGHER
        progress?.direction == ArDirection.LOWER -> CameraLabel.LOWER_CAMERA
        hint == Hint.MOVE_AROUND -> CameraLabel.AROUND
        else -> null
    }
}

internal data class LeafCallout(val leaf: VisibleLeaf, val label: CameraLabel, val since: Long)

/** Keep the instruction and track together across inspection rotation, but follow the latest box. */
internal class LiveCallouts {
    private var previous: List<LeafCallout> = emptyList()

    fun select(leaves: List<VisibleLeaf>, sampling: Boolean, now: Long): List<LeafCallout> {
        val selected = ArrayList<LeafCallout>(LIMIT)
        leaves.firstOrNull { it.locked }?.let { selected.add(LeafCallout(it, leafLabel(it), now)) }
        for (held in previous) {
            if (selected.size == LIMIT) break
            if (held.leaf.locked) continue
            val current = leaves.firstOrNull { it.id == held.leaf.id } ?: continue
            if (current.locked) continue
            if (sampling && current.finished && !current.sampled) continue
            if (now - held.since < HOLD_MS && current.finished == held.leaf.finished) {
                selected.add(held.copy(leaf = current))
            }
        }
        while (selected.size < LIMIT) {
            var best: VisibleLeaf? = null
            var priority = 0
            for (leaf in leaves) {
                if (selected.any { it.leaf.id == leaf.id }) continue
                val rank = when {
                    leaf.finished -> if (!sampling || leaf.sampled) 1 else 0
                    leaf.primary -> 4
                    leaf.flagged -> 3
                    leaf.checking -> 2
                    else -> 0
                }
                if (rank > priority) {
                    best = leaf
                    priority = rank
                }
            }
            val leaf = best ?: break
            val label = leafLabel(leaf)
            val since = previous.firstOrNull { it.leaf.id == leaf.id && it.label == label }?.since ?: now
            selected.add(LeafCallout(leaf, label, since))
        }
        previous = selected
        return selected
    }

    private companion object {
        const val LIMIT = 2
        const val HOLD_MS = 1_200L
    }
}
