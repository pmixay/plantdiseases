package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse

/** One immutable upload slot. Each box marks the target leaf in its own upright photo. */
class LiveCandidate internal constructor(
    val id: Int,
    val timestampMs: Long,
    val box: Box,
    /** The phone saw nothing wrong on this leaf. The report compares that with the server's answer. */
    val audit: Boolean,
    /** The third of the collected leaves it sits in: 0 upper, 1 middle, 2 lower. Null when unknown. */
    val band: Int?,
    private val bytes: ByteArray,
    /** The same leaf from other sides. */
    private val sides: List<LeafPhoto> = emptyList(),
    private val merge: (AnalysisResponse, Box) -> Boolean,
) {
    val jpeg: ByteArray get() = bytes.copyOf()

    /** How many photos of the leaf there are. The first one is [jpeg], the best. */
    val photoCount get() = 1 + sides.size

    internal fun jpegAt(index: Int): ByteArray = if (index == 0) jpeg else sides[index - 1].jpeg

    internal fun boxAt(index: Int): Box = if (index == 0) box else sides[index - 1].box

    /** The photo an answer is about. Its detection means nothing on the others. */
    internal fun leadOf(analysis: AnalysisResponse?): Int = analysis?.views?.lead?.takeIf { it in 0..sides.size } ?: 0

    fun apply(analysis: AnalysisResponse): Boolean = merge(analysis, boxAt(leadOf(analysis)))
}

/**
 * The photos of the collected leaves, at most eight leaves, all of them for the server. Each leaf has
 * its best photo and those from other sides.
 * A later, less sharp look can change a leaf's local state without replacing its photo, so the
 * ledger is read again before ranking or applying a response.
 */
class LiveCandidates {
    private class Photo(
        val id: Int,
        val ledger: EvidenceLedger,
        val timestampMs: Long,
        val box: Box,
        val bytes: ByteArray,
        val sides: List<LeafPhoto> = emptyList(),
    ) {
        fun with(sides: List<LeafPhoto>) = Photo(id, ledger, timestampMs, box, bytes, sides)

        val verdict get() = ledger.verdict
        val risk get() = EvidenceLedger.risk(verdict.probabilities)
    }

    private val photos = LinkedHashMap<Int, Photo>()
    private val chosen = mutableSetOf<Int>()
    private var bands = emptyMap<Int, Int>()

    /** Where the collected leaves sit, by their id. Known when the pass is over. */
    @Synchronized
    internal fun place(bands: Map<Int, Int>) {
        this.bands = bands
    }

    /** A tapped leaf goes first, whether it was tapped before or after it was collected. */
    @Synchronized
    internal fun markChosen(id: Int) {
        chosen.add(id)
    }

    /** False when nothing was stored: the photo is unusable, older than the one kept, or all places are taken. */
    @Synchronized
    fun offer(
        trackId: Int,
        ledger: EvidenceLedger,
        timestampMs: Long,
        box: Box,
        jpeg: ByteArray,
        selected: Boolean = false,
    ): Boolean {
        val verdict = ledger.verdict
        if (verdict.serverConfirmed || verdict.bestTimestampMs != timestampMs) return false
        if (!box.valid || jpeg.size !in 1..MAX_PHOTO_BYTES) return false
        val previous = photos[trackId]
        if (previous == null && photos.size == MAX_PHOTOS) return false
        if (previous != null && (previous.ledger !== ledger || previous.timestampMs >= timestampMs)) return false
        if (selected) chosen.add(trackId)
        photos[trackId] = Photo(trackId, ledger, timestampMs, box, jpeg.copyOf(), previous?.sides.orEmpty())
        return true
    }

    /** The leaf from its other sides. Replaces the ones kept so far. */
    @Synchronized
    internal fun keepSides(trackId: Int, sides: List<LeafPhoto>) {
        val best = photos[trackId] ?: return
        photos[trackId] = best.with(sides.filter { it.usable }.take(MAX_SIDES - 1))
    }

    /** Another leaf takes this place. */
    @Synchronized
    internal fun drop(trackId: Int) {
        photos.remove(trackId)
        chosen.remove(trackId)
    }

    /** Tapped leaves, then suspicious ones, then the rest, the ones the phone could not judge last. */
    @Synchronized
    fun select(): List<LiveCandidate> = photos.values
        .filter { !it.verdict.serverConfirmed && it.verdict.bestTimestampMs == it.timestampMs }
        .sortedWith(
            compareByDescending<Photo> { it.id in chosen }
                .thenByDescending { it.verdict.flagged }
                .thenByDescending { it.risk }
                .thenByDescending { it.verdict.independentViews }
                .thenBy { it.id },
        )
        .map { photo ->
            val snapshot = photo.verdict
            val audit = snapshot.state == LeafState.SEEN || snapshot.state == LeafState.HEALTHY
            LiveCandidate(photo.id, photo.timestampMs, photo.box, audit, bands[photo.id], photo.bytes, photo.sides) { analysis, box ->
                synchronized(this) {
                    photos[photo.id] === photo &&
                        photo.verdict === snapshot &&
                        photo.ledger.applyConfirmation(analysis, photo.timestampMs, box)
                }
            }
        }

    @Synchronized
    fun clear() {
        photos.clear()
        chosen.clear()
        bands = emptyMap()
    }

    internal companion object {
        const val MAX_PHOTOS = 8

        /** Photos of one leaf. */
        const val MAX_SIDES = 3
        const val MAX_PHOTO_BYTES = 1024 * 1024
        const val MAX_PHOTO_SIDE = 1024
    }
}
