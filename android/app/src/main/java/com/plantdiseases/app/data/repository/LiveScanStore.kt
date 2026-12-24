package com.plantdiseases.app.data.repository

import android.util.Log
import com.plantdiseases.app.data.local.LiveScanCard
import com.plantdiseases.app.data.local.LiveScanDao
import com.plantdiseases.app.data.local.LiveScanEntity
import java.io.File
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/** A saved live scan as a list shows it. [cover] is the wide photo, or the first leaf without one. */
data class LiveScanHistoryItem(
    val card: LiveScanCard,
    val cover: File,
    val leaves: List<File>,
)

/**
 * Finished live scans on this phone: a `live_scans` row each, and one private
 * directory of photos and one image-free report per pass. Nothing here uploads anything.
 */
class LiveScanStore(
    private val dao: LiveScanDao,
    private val root: File,
) {
    private val mutex = Mutex()

    /**
     * Write the photos, then the row that owns them. A failure removes what was
     * written. Returns true when the pass is saved, also if it already was.
     * [seconds] holds each leaf's second photo, or null for a leaf without one.
     */
    suspend fun save(
        scan: LiveScanEntity,
        overview: ByteArray?,
        leaves: List<() -> ByteArray?>,
        seconds: List<(() -> ByteArray?)?> = emptyList(),
        report: () -> String? = { null },
    ): Boolean =
        withContext(Dispatchers.IO) {
            mutex.withLock {
                val directory = directory(scan.passId) ?: return@withLock false
                try {
                    if (dao.getByPassId(scan.passId) != null) return@withLock true
                    directory.deleteRecursively()
                    check(directory.mkdirs()) { "Cannot create the photo directory" }
                    overview?.let { File(directory, OVERVIEW).writeBytes(it) }
                    leaves.forEachIndexed { index, jpeg ->
                        File(directory, leafName(index)).writeBytes(checkNotNull(jpeg()))
                    }
                    seconds.forEachIndexed { index, jpeg ->
                        jpeg?.invoke()?.let { File(directory, secondName(index)).writeBytes(it) }
                    }
                    report()?.let { File(directory, REPORT).writeText(it) }
                    dao.insertWithPlant(scan)
                    true
                } catch (error: Exception) {
                    Log.w(TAG, "Live scan not saved: ${error.javaClass.simpleName}")
                    directory.deleteRecursively()
                    false
                }
            }
        }

    suspend fun history(): List<LiveScanHistoryItem> = withContext(Dispatchers.IO) { dao.getCards().map(::item) }

    /** The live scans attached to one garden plant, newest first. */
    suspend fun forPlant(plantId: Long): List<LiveScanHistoryItem> =
        withContext(Dispatchers.IO) { dao.getCardsForPlant(plantId).map(::item) }

    /** The plant's latest live scan taken before the time [before], to compare a newer one with. */
    suspend fun previousFor(plantId: Long, before: Long): LiveScanEntity? =
        withContext(Dispatchers.IO) { dao.getPrevious(plantId, before) }

    /** Attach a saved scan to a garden plant. Returns false when the scan or the plant is gone. */
    suspend fun attach(passId: String, plantId: Long): Boolean =
        withContext(Dispatchers.IO) { mutex.withLock { dao.attach(passId, plantId) > 0 } }

    /**
     * Name the plant of a scan saved before its species was known. A scan deleted in the meantime
     * stays deleted. The name is an extra, so a failure is only logged.
     */
    suspend fun setSpecies(passId: String, scientific: String?, common: String?) {
        withContext(Dispatchers.IO) {
            try {
                mutex.withLock { dao.setSpecies(passId, scientific, common) }
            } catch (error: Exception) {
                Log.w(TAG, "Live scan species not saved: ${error.javaClass.simpleName}")
            }
        }
    }

    suspend fun find(passId: String): LiveScanEntity? = withContext(Dispatchers.IO) { dao.getByPassId(passId) }

    private fun item(card: LiveScanCard): LiveScanHistoryItem {
        val leaves = List(card.checked) { leafPhoto(card.passId, it) }
        val overview = overviewPhoto(card.passId)
        return LiveScanHistoryItem(card, overview.takeIf { it.isFile } ?: leaves.firstOrNull() ?: overview, leaves)
    }

    fun overviewPhoto(passId: String) = File(File(root, passId), OVERVIEW)

    fun leafPhoto(passId: String, index: Int) = File(File(root, passId), leafName(index))

    /** The second photo of a leaf. Only a leaf with a second view in its record has one. */
    fun secondPhoto(passId: String, index: Int) = File(File(root, passId), secondName(index))

    /** The scan's image-free performance report, for sharing. Missing on scans from the first builds. */
    fun reportFile(passId: String) = File(File(root, passId), REPORT)

    /** The row goes first: a directory left behind by a failure is swept by [purgeOrphans]. */
    suspend fun delete(passId: String) {
        withContext(Dispatchers.IO) {
            mutex.withLock {
                dao.deleteByPassId(passId)
                directory(passId)?.deleteRecursively()
            }
        }
    }

    suspend fun clearAll() {
        withContext(Dispatchers.IO) {
            mutex.withLock {
                dao.deleteAll()
                root.deleteRecursively()
            }
        }
    }

    /** Remove photo directories without a row, left by a process death between the two writes. */
    suspend fun purgeOrphans() {
        withContext(Dispatchers.IO) {
            mutex.withLock {
                val directories = root.listFiles().orEmpty()
                if (directories.isEmpty()) return@withLock
                val owned = dao.getPassIds().toSet()
                directories.filter { it.name !in owned }.forEach { it.deleteRecursively() }
            }
        }
    }

    /** Only a UUID names a directory, so no id can point outside [root]. */
    private fun directory(passId: String): File? =
        runCatching { UUID.fromString(passId) }.getOrNull()?.let { File(root, passId) }

    companion object {
        /** Under the app's private files, which the backup rules exclude like the photo scans. */
        const val DIRECTORY = "live_scans"
        private const val TAG = "LiveScanStore"
        private const val OVERVIEW = "overview.jpg"
        private const val REPORT = "report.json"

        private fun leafName(index: Int) = "leaf_$index.jpg"

        private fun secondName(index: Int) = "leaf_${index}_second.jpg"
    }
}
