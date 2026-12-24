package com.plantdiseases.app.ui.gallery

import com.plantdiseases.app.data.model.ScanHistoryItem
import com.plantdiseases.app.data.repository.LiveScanHistoryItem

/** One card of the scan history. The two kinds have separate tables, so their ids can collide. */
sealed interface GalleryItem {
    val timestamp: Long
    val isHealthy: Boolean
    val isDiseased: Boolean

    data class Photo(val scan: ScanHistoryItem) : GalleryItem {
        override val timestamp get() = scan.timestamp
        override val isHealthy get() = scan.isHealthy && !scan.isNotAPlant

        // Diseased = real plant disease only. NAP rows are neither
        // healthy nor diseased; they belong to neither bucket.
        override val isDiseased get() = !scan.isHealthy && !scan.isNotAPlant
    }

    /**
     * A live scan that is inconclusive, or only looks healthy, is neither healthy nor diseased and
     * shows under All. A likely disease is among the diseased ones, and its card says it is not certain.
     */
    data class Live(val scan: LiveScanHistoryItem) : GalleryItem {
        override val timestamp get() = scan.card.timestamp
        override val isHealthy get() = scan.card.isHealthy
        override val isDiseased get() = scan.card.isDiseased
    }
}

/** Both kinds in one list, newest first. */
internal fun mergeGallery(photos: List<ScanHistoryItem>, live: List<LiveScanHistoryItem>): List<GalleryItem> =
    (photos.map { GalleryItem.Photo(it) } + live.map { GalleryItem.Live(it) }).sortedByDescending { it.timestamp }
