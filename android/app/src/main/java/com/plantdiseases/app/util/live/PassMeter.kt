package com.plantdiseases.app.util.live

/**
 * The times that show whether a pass keeps its budgets. Any thread may report, any thread may read.
 * All times are on the clock of the pass, in milliseconds.
 */
internal class PassMeter(private val startedMs: Long) {
    private var firstImage: Long? = null
    private var lastImage = 0L
    private var images = 0
    private var firstUpdate: Long? = null
    private var lastUpdate = 0L
    private var updates = 0
    private var modelsReady: Long? = null
    private var firstBox: Long? = null
    private var firstLeaf: Long? = null
    private var size: String? = null
    private var stills = 0
    private var stillsUsed = 0
    private var stillSize: String? = null
    private val latency = TimingSamples()
    private val stillTime = TimingSamples()
    val motion = TimingSamples()

    /** The camera delivered an image, whether or not the detector wants it. */
    @Synchronized
    fun image(nowMs: Long) {
        if (firstImage == null) firstImage = nowMs
        lastImage = nowMs
        images++
    }

    @Synchronized
    fun size(width: Int, height: Int) {
        if (size == null) size = "${width}x$height"
    }

    @Synchronized
    fun ready(nowMs: Long) {
        if (modelsReady == null) modelsReady = nowMs
    }

    /** An update is on its way to the screen. [still] ones are not part of the rate. */
    @Synchronized
    fun update(nowMs: Long, frame: LiveFrame, still: Boolean) {
        if (firstUpdate == null) firstUpdate = nowMs
        lastUpdate = nowMs
        updates++
        if (!still) latency.addNanos((nowMs - frame.timestampMs) * 1_000_000)
        if (firstBox == null && frame.leaves.isNotEmpty()) firstBox = nowMs
        if (firstLeaf == null && frame.collected.isNotEmpty()) firstLeaf = nowMs
    }

    @Synchronized
    fun stillAsked() {
        stills++
    }

    @Synchronized
    fun stillTaken(width: Int, height: Int) {
        stillSize = "${width}x$height"
    }

    @Synchronized
    fun stillDone(askedMs: Long, nowMs: Long) {
        stillsUsed++
        stillTime.addNanos((nowMs - askedMs) * 1_000_000)
    }

    @Synchronized
    fun fill(report: LiveSessionReport): LiveSessionReport {
        val delay = latency.aggregate()
        val moved = motion.aggregate()
        // Without a detector the images themselves are all there is to count.
        val begin = firstUpdate ?: firstImage ?: 0L
        val end = if (updates > 0) lastUpdate else lastImage
        return report.copy(
            frames = if (updates > 0) updates else images,
            elapsedMs = end - begin,
            cameraFps = firstImage?.let { rate(images, lastImage - it) },
            updatesPerSecond = firstUpdate?.let { rate(updates, lastUpdate - it) },
            imageSize = size,
            latencyMs = delay.meanMs,
            latencyP90Ms = delay.p90Ms,
            motionMs = moved.meanMs,
            motionP90Ms = moved.p90Ms,
            stills = stills,
            stillsUsed = stillsUsed,
            stillMs = stillTime.aggregate().meanMs,
            stillSize = stillSize,
            firstImageMs = firstImage?.minus(startedMs),
            modelsReadyMs = modelsReady?.minus(startedMs),
            firstBoxMs = firstBox?.minus(startedMs),
            firstLeafMs = firstLeaf?.minus(startedMs),
        )
    }

    /** The first and the last one frame the time, so there is one interval less than images. */
    private fun rate(count: Int, elapsedMs: Long): Double? =
        if (count > 1 && elapsedMs > 0) (count - 1) * 1_000.0 / elapsedMs else null
}
