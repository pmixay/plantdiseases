package com.plantdiseases.app.util.live

import android.app.Application
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveReviewStateTest {
    @Test
    fun emptyQueueHasNoProgress() {
        assertEquals(0, captureProgress(emptyList()))
    }

    @Test
    fun queueMovesThroughRealConfirmationStates() {
        assertEquals(
            listOf(CaptureCheckStatus.QUEUED, CaptureCheckStatus.QUEUED),
            captureChecks(listOf(1, 2), false, false, false, emptySet()).map { it.status },
        )
        assertEquals(
            listOf(CaptureCheckStatus.CHECKING, CaptureCheckStatus.CHECKING),
            captureChecks(listOf(1, 2), true, true, false, emptySet()).map { it.status },
        )
        val done = captureChecks(listOf(1, 2), true, false, false, setOf(1))
        assertEquals(listOf(CaptureCheckStatus.DONE, CaptureCheckStatus.DONE), done.map { it.status })
        assertEquals(100, captureProgress(done))
        assertEquals(
            listOf(CaptureCheckStatus.FAILED, CaptureCheckStatus.FAILED),
            captureChecks(listOf(1, 2), true, false, true, emptySet()).map { it.status },
        )
    }

    @Test
    fun singleAndManyCaptureQueuesKeepTheirOrder() {
        assertEquals(
            listOf(7),
            captureChecks(listOf(7), false, false, false, emptySet()).map { it.id },
        )
        val many = captureChecks((1..8).toList(), true, true, false, emptySet())
        assertEquals((1..8).toList(), many.map { it.id })
        assertEquals(0, captureProgress(many))
    }
}
