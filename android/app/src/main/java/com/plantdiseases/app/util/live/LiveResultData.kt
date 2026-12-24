package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.local.LiveScanEntity
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.LiveLeafView
import com.plantdiseases.app.data.model.LiveScanLeaf
import com.plantdiseases.app.data.model.LiveScanRecord
import com.plantdiseases.app.data.repository.LiveScanStore
import java.io.File

/** Reads one JPEG off the main thread. Null when the photo is gone. */
internal typealias LivePhoto = () -> ByteArray?

internal data class LiveSpecies(val scientific: String?, val common: String?)

/** Everything the result pages show, from the pass still in memory or from a saved scan. */
internal class LiveResultData(
    val leaves: List<LiveScanLeaf>,
    val photos: List<LivePhoto>,
    /** The second photo of each leaf, or null for a leaf with one photo. */
    val secondPhotos: List<LivePhoto?> = emptyList(),
    /** Leaves with a photo that is still being checked. */
    pending: Set<Int> = emptySet(),
    /** Every photo has been checked. Until then the page shows progress and no plant verdict. */
    val complete: Boolean = true,
    val species: LiveSpecies? = null,
) {
    val rows = leaves.map { it.row(it.id in pending) }
    val combined = combineLiveVerdict(rows)

    /** Leaves that are no longer waiting, out of [leaves]. */
    val answered = rows.count { !it.waiting }

    /** Where most of the damage sits: 0 upper, 1 middle, 2 lower leaves. Null when nothing can be said. */
    val band = if (complete) affectedBand(rows) else null

    /** The photo that the answer and box of the row at [index] belong to. */
    fun photo(index: Int): LivePhoto =
        secondPhotos.getOrNull(index).takeIf { rows[index].view > 0 } ?: photos[index]
}

internal val LiveScanLeaf.box get() = Box(left, top, right, bottom)

internal val LiveLeafView.box get() = Box(left, top, right, bottom)

internal fun LiveScanLeaf.row(pending: Boolean = false) =
    LiveLeafRow(id, response, confirmed, box, second, band, pending)

/** Only what the pages show: no timing, feedback receipt or community capability. */
internal fun liveScanLeaf(
    id: Int,
    box: Box,
    response: AnalysisResponse?,
    confirmed: Boolean,
    band: Int? = null,
    second: LiveLeafView? = null,
) = LiveScanLeaf(
    id = id,
    left = box.left,
    top = box.top,
    right = box.right,
    bottom = box.bottom,
    confirmed = confirmed,
    response = response?.shown(),
    band = band,
    second = second,
)

/** The second photo of a leaf, stripped like [liveScanLeaf]. */
internal fun liveLeafView(box: Box, response: AnalysisResponse?, confirmed: Boolean) = LiveLeafView(
    left = box.left,
    top = box.top,
    right = box.right,
    bottom = box.bottom,
    confirmed = confirmed,
    response = response?.shown(),
)

private fun AnalysisResponse.shown() = copy(elapsedMs = null, scanId = null, feedbackReceipt = null)

internal fun liveScanEntity(
    passId: String,
    leaves: List<LiveScanLeaf>,
    species: LiveSpecies?,
    timestamp: Long,
    plantId: Long? = null,
): LiveScanEntity {
    val combined = combineLiveVerdict(leaves.map { it.row() })
    // Uncertain diseases beside a healthy verdict stay on the page, off the gallery card.
    val diseases = combined.diseases.takeIf { combined.main?.isHealthy == false }.orEmpty()
    return LiveScanEntity(
        passId = passId,
        timestamp = timestamp,
        speciesScientific = species?.scientific,
        speciesCommon = species?.common,
        classKey = combined.main?.classKey,
        diseaseName = combined.main?.diseaseName.orEmpty(),
        diseaseNameRu = combined.main?.diseaseNameRu.orEmpty(),
        checked = combined.checked,
        healthy = combined.healthy,
        unresolved = combined.unresolved,
        affected = diseases.firstOrNull()?.count ?: 0,
        diseaseCount = diseases.size,
        resultJson = LiveScanRecord(leaves = leaves).toJson(),
        uncertain = combined.uncertain,
        plantId = plantId,
    )
}

/** Null when the stored result cannot be read by this build. */
internal fun LiveScanEntity.toResultData(store: LiveScanStore): LiveResultData? {
    val leaves = LiveScanRecord.fromJson(resultJson)?.leaves ?: return null
    return LiveResultData(
        leaves = leaves,
        photos = leaves.indices.map { store.leafPhoto(passId, it).asLivePhoto() },
        secondPhotos = leaves.mapIndexed { index, leaf ->
            leaf.second?.let { store.secondPhoto(passId, index).asLivePhoto() }
        },
        species = species(),
    )
}

internal fun LiveScanEntity.species() =
    LiveSpecies(speciesScientific, speciesCommon).takeIf { it.scientific != null || it.common != null }

internal fun File.asLivePhoto(): LivePhoto = { runCatching { readBytes() }.getOrNull() }

/**
 * Leaves with a certain disease answer, out of the [clear] ones: those with any certain answer. The
 * [unclear] rest may be sick too, so a page that shows the counts has to name them as well.
 */
internal data class LiveLeafShare(val affected: Int, val clear: Int, val unclear: Int)

/**
 * Two scans of one plant side by side. They may have looked at different leaves, so this
 * supports a statement about the two counts and none about a single leaf.
 */
internal data class LiveComparison(
    val now: LiveLeafShare,
    val before: LiveLeafShare,
    val beforeTimestamp: Long,
)

/** Null when most leaves of one of the scans are unclear: the difference could be in the photos alone. */
internal fun compareLiveScans(rows: List<LiveLeafRow>, previous: LiveScanEntity): LiveComparison? {
    val now = rows.affectedShare() ?: return null
    val before = LiveScanRecord.fromJson(previous.resultJson)?.leaves?.map { it.row() }?.affectedShare()
        ?: return null
    return LiveComparison(now, before, previous.timestamp)
}

private fun List<LiveLeafRow>.affectedShare(): LiveLeafShare? {
    val (clear, unclear) = partition { it.certain }
    if (clear.isEmpty() || clear.size < unclear.size) return null
    return LiveLeafShare(clear.count { it.state == LeafState.DISEASED }, clear.size, unclear.size)
}
