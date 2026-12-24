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
    val photos: List<LivePhoto>,
) {
    val rows = leaves.map { it.row() }
    val combined = combineLiveVerdict(rows)
}

internal val LiveScanLeaf.box get() = Box(left, top, right, bottom)

internal fun LiveScanLeaf.row() = LiveLeafRow(id, response, confirmed, box)

/** Only what the pages show: no timing, feedback receipt or community capability. */
internal fun liveScanLeaf(id: Int, box: Box, response: AnalysisResponse?, confirmed: Boolean) = LiveScanLeaf(
    id = id,
    left = box.left,
    top = box.top,
    right = box.right,
    bottom = box.bottom,
    confirmed = confirmed,
    response = response?.copy(elapsedMs = null, scanId = null, feedbackReceipt = null),
)

internal fun liveScanEntity(
    passId: String,
    leaves: List<LiveScanLeaf>,
    species: LiveSpecies?,
    timestamp: Long,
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
    )
}

/** Null when the stored result cannot be read by this build. */
internal fun LiveScanEntity.toResultData(store: LiveScanStore): LiveResultData? {
    val leaves = LiveScanRecord.fromJson(resultJson)?.leaves ?: return null
    return LiveResultData(leaves, leaves.indices.map { store.leafPhoto(passId, it).asLivePhoto() })
}

internal fun LiveScanEntity.species() =
    LiveSpecies(speciesScientific, speciesCommon).takeIf { it.scientific != null || it.common != null }

internal fun File.asLivePhoto(): LivePhoto = { runCatching { readBytes() }.getOrNull() }
