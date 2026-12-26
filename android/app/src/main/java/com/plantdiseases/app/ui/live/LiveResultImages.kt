package com.plantdiseases.app.ui.live

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.widget.ImageView
import androidx.core.view.isInvisible
import androidx.core.view.isVisible
import androidx.lifecycle.lifecycleScope
import com.plantdiseases.app.R
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.databinding.LiveResultPageBinding
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.LeafDetector
import com.plantdiseases.app.util.live.LeafSensitivity
import com.plantdiseases.app.util.live.LiveLeafRow
import com.plantdiseases.app.util.live.LivePhoto
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal class LiveResultImages(
    activity: LiveResultActivity,
    private val plant: LiveResultPageBinding,
    private val leaf: LiveResultPageBinding,
) {
    private val context = activity.applicationContext
    private val scope = activity.lifecycleScope
    private var display: Deferred<Bitmap?>? = null
    private var sensitivity: Job? = null

    /** By leaf index. The waiting photos, the leaf list and the findings show the same pictures. */
    private val thumbnails = mutableMapOf<Int, Deferred<Bitmap?>>()

    /** The wide photo. [find] looks for its leaves, which get neutral outlines. */
    fun overview(photo: LivePhoto, find: suspend (Bitmap) -> List<Box>) {
        scope.launch {
            val bitmap = show(plant, photo, null) ?: return@launch
            val boxes = find(bitmap)
            if (boxes.isNotEmpty()) plant.photo.outline(boxes.map { LeafOutline(it) })
        }
    }

    /**
     * The review keeps the wide photo without its geometry, so its outlines come from a
     * fresh detection on that photo. Empty when the detector cannot run.
     */
    suspend fun detect(bitmap: Bitmap, detectorSize: Int): List<Box> = withContext(inferenceWorker) {
        runCatching {
            val detector = LeafDetector.create(context, detectorSize) ?: return@runCatching emptyList<Box>()
            try {
                detector.detect(bitmap).map { it.box }
            } finally {
                detector.close()
            }
        }.getOrDefault(emptyList())
    }

    /** Without a wide photo the leading leaf stands in for the plant. */
    fun cover(photo: LivePhoto, box: Box, row: LiveLeafRow) {
        scope.launch {
            if (show(plant, photo, box) != null) plant.photo.outline(listOf(LeafOutline(box, row.outline)))
        }
    }

    private suspend fun show(page: LiveResultPageBinding, photo: LivePhoto, focus: Box?): Bitmap? {
        val bitmap = withContext(Dispatchers.IO) { photo()?.let { decode(it) } }
        page.photoPlaceholder.isVisible = bitmap == null
        page.photo.isInvisible = bitmap == null
        page.photo.show(bitmap, focus)
        return bitmap
    }

    /** The leaf itself, cut from its photo. The placeholder stays when the photo is gone. */
    fun thumbnail(view: ImageView, index: Int, photo: LivePhoto, box: Box) {
        val picture = thumbnails.getOrPut(index) {
            scope.async(Dispatchers.IO) { photo()?.let { decode(it, 2) }?.let { crop(it, box) } }
        }
        scope.launch { picture.await()?.let(view::setImageBitmap) }
    }

    /** One more photo of the leaf on the leaf page. It holds little else, so it is shown as it is. */
    fun side(view: ImageView, photo: LivePhoto) {
        scope.launch {
            withContext(Dispatchers.IO) { photo()?.let { decode(it, 2) } }?.let(view::setImageBitmap)
        }
    }

    private fun crop(bitmap: Bitmap, box: Box): Bitmap {
        val left = ((box.left - CROP_MARGIN) * bitmap.width).toInt().coerceIn(0, bitmap.width - 1)
        val top = ((box.top - CROP_MARGIN) * bitmap.height).toInt().coerceIn(0, bitmap.height - 1)
        val right = ((box.right + CROP_MARGIN) * bitmap.width).toInt().coerceIn(left + 1, bitmap.width)
        val bottom = ((box.bottom + CROP_MARGIN) * bitmap.height).toInt().coerceIn(top + 1, bitmap.height)
        val leaf = Bitmap.createBitmap(bitmap, left, top, right - left, bottom - top)
        if (leaf !== bitmap) bitmap.recycle()
        return leaf
    }

    private fun decode(bytes: ByteArray, sample: Int = 1): Bitmap? =
        try {
            // The scan already caps the long side of every photo at 1024 px.
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
        } catch (_: OutOfMemoryError) {
            null
        }

    fun reset() {
        display?.cancel()
        sensitivity?.cancel()
        leaf.photo.show(null)
        leaf.photo.isInvisible = true
        leaf.photoPlaceholder.isVisible = false
        explain("")
        leaf.explain.isEnabled = true
        leaf.explain.setText(R.string.live_scan_explain)
        leaf.explain.setOnClickListener(null)
    }

    private fun explain(text: String) {
        leaf.explanation.text = text
        leaf.explanation.isVisible = text.isNotEmpty()
    }

    fun leaf(photo: LivePhoto, box: Box, row: LiveLeafRow) {
        reset()
        val answer = row.answer?.takeIf { row.certain && !it.isHealthy }
        leaf.explain.isVisible = answer != null
        val shown = scope.async {
            show(leaf, photo, box).also { bitmap ->
                if (bitmap != null) {
                    leaf.photo.outline(listOf(LeafOutline(box, row.outline)))
                } else {
                    leaf.explain.isVisible = false
                    leaf.photoLabel.isVisible = false
                }
            }
        }
        display = shown
        if (answer != null) bindExplain(shown, box, answer)
    }

    private fun bindExplain(photo: Deferred<Bitmap?>, box: Box, answer: AnalysisResponse) {
        var shown = false
        leaf.explain.setOnClickListener {
            if (shown) {
                leaf.photo.highlight(emptyList())
                explain("")
                leaf.explain.setText(R.string.live_scan_explain)
                shown = false
                return@setOnClickListener
            }
            explain(leaf.root.context.getString(R.string.live_scan_explaining))
            leaf.explain.isEnabled = false
            sensitivity = scope.launch {
                val bitmap = photo.await() ?: return@launch
                val cells = withContext(inferenceWorker) {
                    LeafSensitivity.analyze(context, bitmap, box, answer) { isActive }
                }
                shown = cells.isNotEmpty()
                leaf.explain.isVisible = shown
                leaf.explain.isEnabled = true
                leaf.explain.setText(R.string.live_scan_hide_map)
                val note = if (shown) R.string.live_scan_map_note else R.string.live_scan_no_map
                explain(leaf.root.context.getString(note))
                leaf.photo.highlight(cells)
            }
        }
    }

    private companion object {
        const val CROP_MARGIN = 0.05f

        // A cancelled native invocation may still be unwinding when the activity is recreated.
        private val inferenceWorker = Dispatchers.Default.limitedParallelism(1)
    }
}
