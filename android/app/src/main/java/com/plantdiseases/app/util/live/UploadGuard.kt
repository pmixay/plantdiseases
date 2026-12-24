package com.plantdiseases.app.util.live

/**
 * The last check of a leaf photo on the phone. The pass never keeps a photo that fails it, so
 * such a photo is neither sent nor charged. The quality is that of the photographed frame.
 */
internal object UploadGuard {
    const val MAX_BYTES = 1_048_576

    fun accepts(photo: LeafPhoto, quality: Quality): Boolean =
        sendable(photo.jpeg, photo.box) &&
            photo.width <= LiveTuning.PHOTO_MAX_SIDE &&
            photo.height <= LiveTuning.PHOTO_MAX_SIDE &&
            quality.cropShortSidePx >= LiveTuning.PHOTO_MIN_SIDE &&
            quality.usable

    fun sendable(jpeg: ByteArray, box: Box): Boolean = jpeg.size in 1..MAX_BYTES && box.valid
}
