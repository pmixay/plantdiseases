package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ArLeafMapTest {
    private val views = ArViewHistory()
    private val map = ArLeafMap(views)
    private val leaf = ArWorldPoint(0.03f, 0.02f, -0.4f)
    private var now = 0L

    /** One detector result with one leaf, seen from a new camera place. */
    private fun look(
        x: Float = 0f,
        yaw: Float = 0f,
        point: ArWorldPoint = leaf,
        id: Int = 1,
        collected: Boolean = false,
    ): Box {
        now += 100L
        val view = ArViews.at(now, x = x, yaw = yaw)
        views.add(view)
        val box = ArViews.box(view, point)
        map.see(id, box, now, null, collected)
        map.show(setOf(id), now)
        return box
    }

    private fun move(x: Float = 0f, z: Float = 0f, yaw: Float = 0f) {
        now += 33L
        views.add(ArViews.at(now, x = x, z = z, yaw = yaw))
    }

    @Test
    fun twoLooksFromTheSideFindTheLeaf() {
        look()
        assertNull(map.place(1))
        look(x = 0.04f)
        assertTrue(checkNotNull(map.place(1)).distanceTo(leaf) < 0.005f)
        look(x = 0.08f)
        assertTrue(checkNotNull(map.place(1)).distanceTo(leaf) < 0.005f)
    }

    @Test
    fun turningOnTheSpotSaysNothingAboutTheDistance() {
        for (yaw in 0..10) look(yaw = yaw - 5f)
        assertNull(map.place(1))
    }

    @Test
    fun aNumberThatMovesToAnotherLeafStartsAgain() {
        look()
        look(x = 0.06f)
        assertNotNull(map.place(1))
        look(x = 0.06f, point = ArWorldPoint(0.15f, 0f, -0.5f))
        assertNull(map.place(1))
    }

    @Test
    fun aCutOffBoxIsNotUsedToFindTheLeaf() {
        for (step in 0..3) {
            now += 100L
            views.add(ArViews.at(now, x = step * 0.05f))
            map.see(1, Box(0f, 0.4f, 0.2f, 0.6f), now, null, false)
        }
        assertNull(map.place(1))
    }

    @Test
    fun aBoxFollowsItsLeafBetweenDetections() {
        look()
        val box = look(x = 0.05f)
        val seen = now
        assertEquals(box, map.project(1, box, seen, null))
        move(x = 0.08f)
        val expected = ArViews.box(checkNotNull(views.latest), leaf)
        assertEquals(expected.centerX, checkNotNull(map.project(1, box, seen, null)).centerX, 0.005f)
        move(z = 1f, yaw = 180f)
        assertNull(map.project(1, box, seen, null))
    }

    @Test
    fun anUnknownLeafMovesAtTheTrackersPlaceOrAtTheDistanceOfThePlant() {
        val box = look()
        val seen = now
        map.settle(ArPlant(1, ArWorldPoint(0f, 0f, -0.4f)))
        move(x = 0.05f)
        val expected = ArViews.box(checkNotNull(views.latest), leaf)
        assertEquals(expected.centerX, checkNotNull(map.project(1, box, seen, null)).centerX, 0.001f)
        assertEquals(expected.centerX, checkNotNull(map.project(9, box, seen, leaf)).centerX, 0.001f)
    }

    @Test
    fun withoutTrackingABoxStaysWhereItWasDetected() {
        val box = look()
        views.lost()
        assertEquals(box, map.project(1, box, now, null))
        assertEquals(box, map.project(1, box, now + 60_000L, null))
    }

    @Test
    fun aCollectedLeafKeepsItsMarkInSpace() {
        look()
        look(x = 0.05f, collected = true)
        assertTrue(map.marks().isEmpty())
        map.show(emptySet(), now)
        move(x = -0.05f)
        val expected = ArViews.box(checkNotNull(views.latest), leaf)
        val (u, v) = map.marks().single()
        assertEquals(expected.centerX, u, 0.02f)
        assertEquals(expected.centerY, v, 0.02f)
        move(yaw = 90f)
        assertTrue(map.marks().isEmpty())
        views.lost()
        assertTrue(map.marks().isEmpty())
    }

    @Test
    fun aMarkAtAnAssumedDistanceIsHiddenFromTheSide() {
        look(collected = true)
        map.show(emptySet(), now)
        assertEquals(1, map.marks().size)
        move(x = 0.01f)
        assertEquals(1, map.marks().size)
        move(x = 0.12f, yaw = 10f)
        assertTrue(map.marks().isEmpty())
    }

    @Test
    fun marksMoveWithThePlantButNotWithANewCentre() {
        map.settle(ArPlant(1, ArWorldPoint(0f, 0f, -0.5f)))
        look()
        look(x = 0.05f, collected = true)
        map.show(emptySet(), now)
        val before = map.marks().single().first
        map.settle(ArPlant(1, ArWorldPoint(0.04f, 0f, -0.5f)))
        val corrected = map.marks().single().first
        assertEquals(ArViews.FOCAL_X * 0.04f / 0.4f, corrected - before, 0.005f)
        map.settle(ArPlant(2, ArWorldPoint(0.3f, 0f, -0.7f)))
        assertEquals(corrected, map.marks().single().first, 0f)
    }

    @Test
    fun aLeafFoundAgainUnderANewNumberHasOneMark() {
        look()
        look(x = 0.05f, collected = true)
        look(id = 2)
        look(x = 0.05f, id = 2, collected = true)
        map.show(emptySet(), now)
        assertEquals(1, map.marks().size)
    }
}
