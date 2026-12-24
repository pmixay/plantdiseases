package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse

/** One immutable upload slot. Its box marks the target leaf in its own upright photo. */
class LiveCandidate internal constructor(
    val id: Int,
    val timestampMs: Long,
    val box: Box,
    /** The phone saw nothing wrong on this leaf. The report compares that with the server's answer. */
    val audit: Boolean,
    /** The third of the collected leaves it sits in: 0 upper, 1 middle, 2 lower. Null when unknown. */
    val band: Int?,
    private val bytes: ByteArray,
    private val merge: (AnalysisResponse) -> Boolean,
) {
    val jpeg: ByteArray get() = bytes.copyOf()

    fun apply(analysis: AnalysisResponse): Boolean = merge(analysis)
}

/**
 * The photos of the collected leaves, one per leaf and at most eight, all of them for the server.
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
    ) {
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
        photos[trackId] = Photo(trackId, ledger, timestampMs, box, jpeg.copyOf())
        return true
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
            LiveCandidate(photo.id, photo.timestampMs, photo.box, audit, bands[photo.id], photo.bytes) { analysis ->
                synchronized(this) {
                    photos[photo.id] === photo &&
                        photo.verdict === snapshot &&
                        photo.ledger.applyConfirmation(analysis, photo.timestampMs, photo.box)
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
        const val MAX_PHOTO_BYTES = 1024 * 1024
        const val MAX_PHOTO_SIDE = 1024
    }
}
