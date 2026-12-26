package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.local.LiveScanEntity
import com.plantdiseases.app.data.model.AnalysisResponse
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
    /** The photo each leaf's answer is about. */
    val photos: List<LivePhoto>,
    /** The other photos of each leaf, from other sides. */
    val sides: List<List<LivePhoto>> = emptyList(),
    /** Every leaf has been checked. Until then the page shows the answers so far and no plant verdict. */
    val complete: Boolean = true,
    /** The check still runs, so a leaf without an answer waits for one. */
    checking: Boolean = false,
) {
    val rows = leaves.map { it.row(checking) }
    val combined = combineLiveVerdict(rows)

    /** Where most of the damage sits: 0 upper, 1 middle, 2 lower leaves. Null when nothing can be said. */
    val band = affectedBand(rows)
}

internal val LiveScanLeaf.box get() = Box(left, top, right, bottom)

internal fun LiveScanLeaf.row(pending: Boolean = false) = LiveLeafRow(id, response, confirmed, box, band, pending)

/** Only what the pages show: no timing, feedback receipt or community capability. */
internal fun liveScanLeaf(
    id: Int,
    box: Box,
    response: AnalysisResponse?,
    confirmed: Boolean,
    band: Int? = null,
    sides: Int = 0,
) = LiveScanLeaf(
    id = id,
    left = box.left,
    top = box.top,
    right = box.right,
    bottom = box.bottom,
    confirmed = confirmed,
    response = response?.copy(elapsedMs = null, scanId = null, feedbackReceipt = null),
    band = band,
    sides = sides,
)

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

/** What [liveScanEntity] would say about stored answers. False for answers this build cannot read. */
internal fun liveVerdictIsUncertain(resultJson: String): Boolean {
    val leaves = LiveScanRecord.fromJson(resultJson)?.leaves ?: return false
    return combineLiveVerdict(leaves.map { it.row() }).uncertain
}

/** Null when the stored result cannot be read by this build. */
internal fun LiveScanEntity.toResultData(store: LiveScanStore): LiveResultData? {
    val leaves = LiveScanRecord.fromJson(resultJson)?.leaves ?: return null
    return LiveResultData(
        leaves,
        photos = leaves.indices.map { store.leafPhoto(passId, it).asLivePhoto() },
        sides = leaves.mapIndexed { index, leaf ->
            List(leaf.sides) { store.sidePhoto(passId, index, it).asLivePhoto() }
        },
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
