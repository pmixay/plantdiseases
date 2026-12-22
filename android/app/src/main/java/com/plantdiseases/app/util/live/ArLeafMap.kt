package com.plantdiseases.app.util.live

import kotlin.math.abs
import kotlin.math.min
import kotlin.math.sqrt

/**
 * Finds a leaf in space from the directions it was seen in. The camera poses are known, so two looks
 * from places a few centimetres apart are enough, and no depth map is needed.
 */
internal class ArRayFix {
    // The point with the smallest squared distance to all rays solves [normal] * point = [target].
    private val normal = DoubleArray(6)
    private val target = DoubleArray(3)
    private var first: DoubleArray? = null
    private var lastOrigin: ArWorldPoint? = null
    private var narrowest = 1.0

    /** Null until the leaf was seen from two directions that differ enough. */
    var point: ArWorldPoint? = null
        private set

    fun add(view: ArCameraView, u: Float, v: Float) {
        val from = view.position
        val ahead = view.point(u, v, 1f)
        val x = (ahead.x - from.x).toDouble()
        val y = (ahead.y - from.y).toDouble()
        val z = (ahead.z - from.z).toDouble()
        val length = sqrt(x * x + y * y + z * z)
        if (!length.isFinite() || length <= 0.0) return
        val ray = doubleArrayOf(x / length, y / length, z / length)
        val known = point
        // The tracker moved this number to another leaf. The old directions say nothing about it.
        if (known != null && misses(known, from, ray)) clear()
        // Looking longer from one spot adds no information about the distance.
        if ((lastOrigin?.distanceTo(from) ?: Float.MAX_VALUE) < STEP_METERS) return
        lastOrigin = from
        accumulate(from, ray)
        val start = first ?: ray.also { first = it }
        narrowest = min(narrowest, start[0] * ray[0] + start[1] * ray[1] + start[2] * ray[2])
        if (narrowest <= MIN_COSINE) point = solve()?.takeIf { view.depth(it) in MIN_METERS..MAX_METERS }
    }

    private fun clear() {
        normal.fill(0.0)
        target.fill(0.0)
        first = null
        lastOrigin = null
        narrowest = 1.0
        point = null
    }

    private fun misses(point: ArWorldPoint, from: ArWorldPoint, ray: DoubleArray): Boolean {
        val x = (point.x - from.x).toDouble()
        val y = (point.y - from.y).toDouble()
        val z = (point.z - from.z).toDouble()
        val ahead = x * ray[0] + y * ray[1] + z * ray[2]
        val squared = x * x + y * y + z * z
        val aside = squared - ahead * ahead
        return ahead <= 0.0 || aside > MAX_MISS * MAX_MISS * squared
    }

    private fun accumulate(from: ArWorldPoint, ray: DoubleArray) {
        val (x, y, z) = ray
        val xx = 1 - x * x
        val xy = -x * y
        val xz = -x * z
        val yy = 1 - y * y
        val yz = -y * z
        val zz = 1 - z * z
        normal[0] += xx
        normal[1] += xy
        normal[2] += xz
        normal[3] += yy
        normal[4] += yz
        normal[5] += zz
        target[0] += xx * from.x + xy * from.y + xz * from.z
        target[1] += xy * from.x + yy * from.y + yz * from.z
        target[2] += xz * from.x + yz * from.y + zz * from.z
    }

    private fun solve(): ArWorldPoint? {
        val xx = normal[0]
        val xy = normal[1]
        val xz = normal[2]
        val yy = normal[3]
        val yz = normal[4]
        val zz = normal[5]
        val c00 = yy * zz - yz * yz
        val c01 = xz * yz - xy * zz
        val c02 = xy * yz - xz * yy
        val c11 = xx * zz - xz * xz
        val c12 = xy * xz - xx * yz
        val c22 = xx * yy - xy * xy
        val determinant = xx * c00 + xy * c01 + xz * c02
        if (determinant < 1e-6) return null
        return ArWorldPoint(
            ((c00 * target[0] + c01 * target[1] + c02 * target[2]) / determinant).toFloat(),
            ((c01 * target[0] + c11 * target[1] + c12 * target[2]) / determinant).toFloat(),
            ((c02 * target[0] + c12 * target[1] + c22 * target[2]) / determinant).toFloat(),
        ).takeIf { it.finite }
    }

    private companion object {
        const val STEP_METERS = 0.01f

        /** Five degrees, about 3.5 cm sideways at a distance of 40 cm. */
        const val MIN_COSINE = 0.9962

        /** Sine of the angle by which a ray may pass a known leaf, about nine degrees. */
        const val MAX_MISS = 0.15
        const val MIN_METERS = 0.1f
        const val MAX_METERS = 4f
    }
}

/** The plant centre. [id] changes when it is set anew, but not when ARCore only corrects it. */
internal class ArPlant(val id: Int, val centre: ArWorldPoint)

/**
 * Where the leaves of this pass are in space, and the marks on the collected ones. Main thread only.
 * The camera views come from the render thread as immutable snapshots.
 */
internal class ArLeafMap(private val views: ArViewHistory) {
    private class Leaf {
        val fix = ArRayFix()
        var seenMs = Long.MIN_VALUE
    }

    /** [near] and [far] bound the place while the distance is only assumed. Null once it is known. */
    private class Mark(val place: ArWorldPoint, val near: ArWorldPoint?, val far: ArWorldPoint?) {
        fun shifted(dx: Float, dy: Float, dz: Float) =
            Mark(place.shifted(dx, dy, dz), near?.shifted(dx, dy, dz), far?.shifted(dx, dy, dz))
    }

    private val leaves = HashMap<Int, Leaf>()
    private val marks = LinkedHashMap<Int, Mark>()
    private var visible = emptySet<Int>()
    private var plant: ArPlant? = null

    /** ARCore corrects its map while it learns. The marks move together with the plant. */
    fun settle(next: ArPlant?) {
        val old = plant
        if (next == null || next === old) return
        plant = next
        if (old == null || old.id != next.id) return
        val dx = next.centre.x - old.centre.x
        val dy = next.centre.y - old.centre.y
        val dz = next.centre.z - old.centre.z
        for (entry in marks) entry.setValue(entry.value.shifted(dx, dy, dz))
    }

    /** One leaf of a new detector result. [world] is the tracker's own position, if it has one. */
    fun see(id: Int, box: Box, seenMs: Long, world: ArWorldPoint?, collected: Boolean) {
        val leaf = leaves.getOrPut(id) { Leaf() }
        val fresh = seenMs > leaf.seenMs
        if (fresh) leaf.seenMs = seenMs
        val from = views.at(seenMs) ?: return
        val whole = box.left > EDGE &&
            box.top > EDGE &&
            box.right < 1f - EDGE &&
            box.bottom < 1f - EDGE
        // The middle of a cut-off box is not the middle of the leaf.
        if (fresh && whole) leaf.fix.add(from, box.centerX, box.centerY)
        if (collected && (fresh || id !in marks)) mark(id, leaf.fix.point ?: world, from, box)
    }

    /** Ends one detector result: [ids] are the leaves the overlay draws a box for. */
    fun show(ids: Set<Int>, nowMs: Long) {
        visible = ids
        leaves.values.removeAll { nowMs - it.seenMs > FORGET_MS }
    }

    /** The leaf's place in space, once it was seen from two directions. */
    fun place(id: Int): ArWorldPoint? = leaves[id]?.fix?.point

    /** Where a box found at [seenMs] is on screen with the newest camera pose. Null out of view. */
    fun project(id: Int, box: Box, seenMs: Long, world: ArWorldPoint?): Box? {
        // Without tracking, the place of the last detection is the best there is.
        val now = views.latest ?: return box
        val from = views.at(seenMs) ?: return box
        if (from === now) return box
        val leaf = place(id) ?: world ?: from.point(box.centerX, box.centerY, distance(from))
        return now.follow(box, from, leaf)
    }

    /** View places of the collected leaves that have no box on screen now. */
    fun marks(): List<Pair<Float, Float>> {
        val view = views.latest
        if (view == null || marks.isEmpty()) return emptyList()
        val places = ArrayList<Pair<Float, Float>>(marks.size)
        for ((id, mark) in marks) {
            if (id !in visible) spot(mark, view)?.let(places::add)
        }
        return places
    }

    private fun mark(id: Int, place: ArWorldPoint?, from: ArCameraView, box: Box) {
        val old = marks[id]
        if (place != null) {
            // The same leaf found again under a new number keeps one mark.
            if (old == null) marks.values.removeAll { it.near == null && it.place.distanceTo(place) < SAME_LEAF_METERS }
            marks[id] = Mark(place, null, null)
        } else if (old == null || old.near != null) {
            val assumed = distance(from)

            fun at(meters: Float) = from.point(box.centerX, box.centerY, meters)

            marks[id] = Mark(at(assumed), at(assumed * 0.7f), at(assumed * 1.4f))
        }
    }

    private fun spot(mark: Mark, view: ArCameraView): Pair<Float, Float>? {
        val place = on(view, mark.place) ?: return null
        val (u, v) = place
        if (u !in 0f..1f || v !in 0f..1f) return null
        if (mark.near == null || mark.far == null) return place
        // From the side, a leaf at an assumed distance could be anywhere on a long line. A check
        // mark on the wrong leaf is worse than none.
        val near = on(view, mark.near) ?: return null
        val far = on(view, mark.far) ?: return null
        val certain = abs(near.first - far.first) <= MAX_BLUR && abs(near.second - far.second) <= MAX_BLUR
        return place.takeIf { certain }
    }

    private fun on(view: ArCameraView, point: ArWorldPoint): Pair<Float, Float>? {
        val depth = view.depth(point)
        return if (depth > MIN_METERS) view.across(point, depth) to view.down(point, depth) else null
    }

    private fun distance(from: ArCameraView): Float =
        plant?.let { from.depth(it.centre) }?.takeIf { it in MIN_METERS..MAX_METERS } ?: DEFAULT_METERS

    private companion object {
        const val EDGE = 0.01f
        const val FORGET_MS = 10_000L
        const val SAME_LEAF_METERS = 0.04f
        const val MAX_BLUR = 0.08f
        const val MIN_METERS = 0.15f
        const val MAX_METERS = 3f

        /** Where people hold a phone in front of a plant, used until the centre is known. */
        const val DEFAULT_METERS = 0.5f
    }
}
