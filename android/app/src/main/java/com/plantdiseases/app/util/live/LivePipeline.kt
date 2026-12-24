package com.plantdiseases.app.util.live

import android.graphics.Rect
import android.media.Image
import android.os.SystemClock
import java.util.concurrent.Executor

/** What AR knows about one camera image: where the phone stood and how far away things were. */
internal class ArView(
    val pose: LeafPose?,
    val depth: ArDepthSnapshot?,
    /** Goes up when the person sets the plant centre anew, which starts the directions again. */
    val circle: Int = 0,
)

/** One update as the tracker and the screen need it. */
internal class Detected(
    val image: LiveImage,
    val timestampMs: Long,
    val leaves: List<LeafDetection>,
    val view: ArView? = null,
)

/**
 * The worker of both camera modes. While the detector runs one image, the next one is prepared, and
 * the last one is judged. The camera thread only copies pixels and never waits.
 *
 * Work moves in one direction: a copied image waits for the CPU thread, a prepared one for the
 * detector thread, a finished one for the CPU thread again. At most one image waits in each place,
 * and a newer image replaces one that has waited. An image carries its own boxes, votes and photos
 * from the first step to the last, so they can never belong to two different moments.
 *
 * [cpu] and [gpu] each run one task at a time and outlive the pipeline.
 */
internal class LivePipeline(
    private val cpu: Executor,
    private val gpu: Executor,
    private val stages: Stages,
    private val ar: Boolean = false,
    /** The last thermal reading. 1.0 is where Android starts to throttle hard. */
    private val headroom: () -> Float? = { null },
    private val clock: () -> Long = SystemClock::elapsedRealtime,
) {
    /** The work itself. A failure ends the pass. */
    interface Stages {
        /** CPU thread: fills [batch] from [frame]. */
        fun prepare(frame: CameraFrame, batch: DetectorBatch)

        /** Detector thread. */
        fun detect(batch: DetectorBatch): List<LeafDetection>

        /** CPU thread: tracks, inspects and photographs the leaves of one image, then shows them. */
        fun judge(update: Detected)

        /** Detector thread: one step of a still. Null ends the still without a result. */
        fun detect(still: DetectorStill, step: Int): TileLeaves?

        /** CPU thread. [parts] is null when the still could not be used. */
        fun judge(still: StillJob, parts: List<TileLeaves>?)

        /** Any thread. The pipeline has stopped by itself. */
        fun failed(error: Throwable)
    }

    /** A full-resolution photo on its way through the detector. */
    class StillJob(val image: StillImage, val timestampMs: Long, val askedMs: Long, val scaled: DetectorStill)

    private class Prepared(val frame: CameraFrame, val batch: DetectorBatch, var sinceMs: Long)

    // One image in each step and one to copy into. This is also what bounds the memory.
    private val frames = ArrayDeque(List(FRAMES) { CameraFrame() })
    private val batches = ArrayDeque(List(BATCHES) { DetectorBatch() })
    private val lock = Any()

    // All guarded by the lock.
    private var waiting: CameraFrame? = null
    private var ready: Prepared? = null
    private var preparing = false
    private var detecting = false
    private var detectingSince = 0L
    private var offeredMs = Long.MIN_VALUE / 2
    private var ended = false

    private val prepareMs = RecentMean()
    private val detectMs = RecentMean()

    /** The copy on the camera's thread, and the time a prepared image waited for the detector. */
    val copyTiming = TimingSamples()
    val waitTiming = TimingSamples()

    val stopped get() = synchronized(lock) { ended }

    /** Whether an image taken now would be used, so that nobody copies one in vain. Any thread. */
    fun wantsFrame(nowMs: Long): Boolean = synchronized(lock) {
        val next = ready
        when {
            ended -> false
            nowMs - offeredMs < FramePace.intervalMs(headroom(), ar) - EARLY_MS -> false
            // The CPU thread is still busy with an older image. This one is better.
            waiting != null -> true
            preparing -> false
            next != null -> nowMs - next.frame.timestampMs > STALE_MS
            frames.isEmpty() -> false
            // Take the image as late as possible, so that it is fresh when its turn comes.
            else -> !detecting || nowMs >= detectingSince + detectMs.value - prepareMs.value - LEAD_MS
        }
    }

    /** Copies the visible part of [image] and returns. The image may be closed right after. */
    fun offer(image: Image, crop: Rect, rotation: Int, timestampMs: Long, view: ArView? = null): Unit =
        offer(YuvPlanes.of(image), crop, rotation, timestampMs, view)

    fun offer(planes: YuvPlanes, crop: Rect, rotation: Int, timestampMs: Long, view: ArView? = null) {
        val frame = claim() ?: return
        val start = SystemClock.elapsedRealtimeNanos()
        try {
            frame.copy(planes, crop, rotation, timestampMs, view)
        } catch (error: Exception) {
            fail(error)
            return
        }
        copyTiming.addNanos(SystemClock.elapsedRealtimeNanos() - start)
        synchronized(lock) {
            waiting = frame
            schedule()
        }
    }

    /** An image to copy into: the one a newer image replaces, or a free one. */
    private fun claim(): CameraFrame? {
        synchronized(lock) {
            if (ended) return null
            val now = clock()
            var frame = waiting
            val old = ready
            if (frame == null && old != null && now - old.frame.timestampMs > STALE_MS) {
                ready = null
                release(old.batch)
                frame = old.frame
            }
            if (frame == null) frame = frames.removeLastOrNull() ?: return null
            waiting = null
            offeredMs = now
            return frame
        }
    }

    /** Under the lock: starts every step that has something to do. */
    private fun schedule() {
        if (ended) return
        val next = ready
        if (!detecting && next != null) {
            ready = null
            detecting = true
            detectingSince = clock()
            gpu.execute { guard { detect(next) } }
        }
        if (!preparing && waiting != null && ready == null && batches.isNotEmpty()) {
            preparing = true
            cpu.execute { guard { prepare() } }
        }
    }

    private fun prepare() {
        val job = take() ?: return
        val start = clock()
        stages.prepare(job.frame, job.batch)
        synchronized(lock) {
            job.sinceMs = clock()
            prepareMs.add((job.sinceMs - start).toFloat())
            preparing = false
            ready = job
            schedule()
        }
    }

    /** The newest image, or null when a newer one is just being copied over it. That one comes again. */
    private fun take(): Prepared? {
        synchronized(lock) {
            val frame = waiting
            val batch = if (ended || frame == null) null else batches.removeLastOrNull()
            if (frame == null || batch == null) {
                preparing = false
                return null
            }
            waiting = null
            return Prepared(frame, batch, clock())
        }
    }

    private fun detect(job: Prepared) {
        synchronized(lock) {
            if (ended) return
            // A step of a still may have been in front.
            detectingSince = clock()
            waitTiming.addNanos((detectingSince - job.sinceMs) * 1_000_000)
        }
        val leaves = stages.detect(job.batch)
        val frame = job.frame
        cpu.execute {
            guard {
                if (!stopped) stages.judge(Detected(frame, frame.timestampMs, leaves, frame.view))
                synchronized(lock) {
                    frames.addLast(frame)
                    schedule()
                }
            }
        }
        synchronized(lock) {
            detectMs.add((clock() - detectingSince).toFloat())
            detecting = false
            release(job.batch)
            schedule()
        }
    }

    private fun release(batch: DetectorBatch) {
        batch.clear()
        batches.addLast(batch)
    }

    /**
     * Sends a still through the detector, one part at a time. The detector thread serves waiting
     * camera images in between, so the video goes on at about half its rate.
     */
    fun offer(still: StillJob) {
        if (stopped) stages.judge(still, null) else step(still, emptyList())
    }

    private fun step(still: StillJob, done: List<TileLeaves>) {
        gpu.execute {
            guard {
                val part = if (stopped) null else stages.detect(still.scaled, done.size)
                val parts = part?.let { done + it }
                if (parts == null || parts.size == still.scaled.steps) {
                    cpu.execute { guard { stages.judge(still, parts.takeUnless { stopped }) } }
                } else {
                    step(still, parts)
                }
            }
        }
    }

    /** Accepts nothing more. Steps that already run end on their own, and their results are dropped. */
    fun stop() {
        synchronized(lock) {
            ended = true
            waiting = null
            ready = null
        }
    }

    private inline fun guard(work: () -> Unit) {
        try {
            work()
        } catch (error: Exception) {
            fail(error)
        } catch (error: OutOfMemoryError) {
            fail(error)
        }
    }

    private fun fail(error: Throwable) {
        val first = synchronized(lock) { !ended }
        stop()
        if (first) stages.failed(error)
    }

    private companion object {
        const val FRAMES = 3
        const val BATCHES = 2

        /** Camera images come every 33 ms, give or take. Do not skip one for a millisecond. */
        const val EARLY_MS = 6L
        const val STALE_MS = 120L

        /** Half a camera interval, so that on average the image is ready just in time. */
        const val LEAD_MS = 17f
    }
}
