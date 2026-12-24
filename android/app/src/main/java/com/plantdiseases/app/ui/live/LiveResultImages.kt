package com.plantdiseases.app.ui.live

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.view.Gravity
import android.widget.FrameLayout
import android.widget.ImageView
import androidx.core.view.doOnLayout
import androidx.core.view.isInvisible
import androidx.core.view.isVisible
import androidx.core.view.updateLayoutParams
import androidx.lifecycle.lifecycleScope
import com.plantdiseases.app.R
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.databinding.LiveResultPageBinding
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.LeafDetector
import com.plantdiseases.app.util.live.LeafSensitivity
import com.plantdiseases.app.util.live.LeafState
import com.plantdiseases.app.util.live.LiveLeafRow
import com.plantdiseases.app.util.live.LivePhoto
import com.plantdiseases.app.util.live.LiveResultData
import com.plantdiseases.app.util.live.SensitivityCell
import com.plantdiseases.app.util.live.VisibleLeaf
import com.plantdiseases.app.util.live.box
import kotlin.math.ceil
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** One photo of a leaf and the leaf's place in it. */
internal class LeafPhoto(val load: LivePhoto, val box: Box)

/** The photos of the leaf at [index]: its own one, then its second view if it has one. */
internal fun LiveResultData.leafPhotos(index: Int): List<LeafPhoto> {
    val leaf = leaves[index]
    val second = leaf.second?.let { view -> secondPhotos.getOrNull(index)?.let { LeafPhoto(it, view.box) } }
    return listOfNotNull(LeafPhoto(photos[index], leaf.box), second)
}

/** An uncertain answer is amber: only a certain one is red or green. White while there is none yet. */
internal fun LiveLeafRow.outlineState(): LeafState = if (waiting) LeafState.SEEN else outline

internal class LiveResultImages(
    activity: LiveResultActivity,
    private val plant: LiveResultPageBinding,
    private val leaf: LiveResultPageBinding,
) {
    private val context = activity.applicationContext
    private val scope = activity.lifecycleScope
    private var display: Job? = null
    private var sensitivity: Job? = null

    /** Which photo of the leaf is on its page: 0 its own one, 1 its second view. */
    var shownView = 0
        private set

    /**
     * The review keeps the wide photo without its geometry, so its outlines come from a
     * fresh detection on that photo. [detectorSize] is null for a saved scan: photo only.
     */
    fun overview(photo: LivePhoto, detectorSize: Int?) {
        scope.launch {
            val bitmap = show(plant, photo, emptyList(), null) ?: return@launch
            if (detectorSize == null) return@launch
            val boxes = withContext(inferenceWorker) {
                // A worker owns a separate bitmap since detaching the view recycles its image.
                val copy = photo()?.let { decode(it) } ?: return@withContext emptyList<VisibleLeaf>()
                try {
                    detect(copy, detectorSize)
                } finally {
                    copy.recycle()
                }
            }
            if (!bitmap.isRecycled) plant.photo.show(boxes, bitmap)
        }
    }

    /** Without a wide photo the leading leaf stands in for the plant. */
    fun cover(photo: LivePhoto, box: Box, row: LiveLeafRow) {
        scope.launch { show(plant, photo, outline(box, row), box) }
    }

    private fun detect(bitmap: Bitmap, size: Int): List<VisibleLeaf> = runCatching {
        val detector = LeafDetector.create(context, size) ?: return@runCatching emptyList<VisibleLeaf>()
        try {
            detector.detect(bitmap).mapIndexed { index, detection ->
                VisibleLeaf(index, detection.box, LeafState.SEEN)
            }
        } finally {
            detector.close()
        }
    }.getOrDefault(emptyList())

    private fun outline(box: Box, row: LiveLeafRow) = listOf(VisibleLeaf(row.id, box, row.outlineState()))

    private suspend fun show(
        page: LiveResultPageBinding,
        photo: LivePhoto,
        outlines: List<VisibleLeaf>,
        focus: Box?,
    ): Bitmap? {
        val bitmap = withContext(Dispatchers.IO) { photo()?.let { decode(it) } }
        page.photoPlaceholder.isVisible = bitmap == null
        page.photo.isInvisible = bitmap == null
        if (bitmap != null) {
            page.photo.fill(bitmap, focus)
            page.photo.show(outlines, bitmap)
        }
        return bitmap
    }

    /**
     * Crops like ImageView's centerCrop, as the regular photo does, keeping [focus] in view.
     * The overlay fits a frame inside its own bounds, so it takes the size of the scaled frame.
     */
    private fun LiveOverlayView.fill(bitmap: Bitmap, focus: Box?) {
        val frame = parent as FrameLayout
        val imageWidth = bitmap.width.toFloat()
        val imageHeight = bitmap.height.toFloat()
        frame.doOnLayout {
            // Layout parameters set during a layout pass would be ignored until the next one.
            frame.post {
                val scale = maxOf(frame.width / imageWidth, frame.height / imageHeight)
                val fullWidth = ceil(imageWidth * scale).toInt()
                val fullHeight = ceil(imageHeight * scale).toInt()
                updateLayoutParams<FrameLayout.LayoutParams> {
                    width = fullWidth
                    height = fullHeight
                    gravity = Gravity.TOP or Gravity.START
                }
                translationX = offset(frame.width, fullWidth, focus?.centerX)
                translationY = offset(frame.height, fullHeight, focus?.centerY)
            }
        }
    }

    private fun offset(visible: Int, full: Int, center: Float?): Float =
        (visible / 2f - full * (center ?: 0.5f)).coerceIn(minOf(0f, (visible - full).toFloat()), 0f)

    /** A row's thumbnail shows the leaf itself. The placeholder stays when the photo is gone. */
    fun thumbnail(view: ImageView, photo: LivePhoto, box: Box): Job = scope.launch {
        val bitmap = withContext(Dispatchers.IO) { photo()?.let { decode(it, 2) }?.let { crop(it, box) } }
        if (bitmap != null) view.setImageBitmap(bitmap)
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
            // LiveFrameAnalyzer already caps the long side at 1024 px.
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
        } catch (_: OutOfMemoryError) {
            null
        }

    fun reset() {
        display?.cancel()
        sensitivity?.cancel()
        leaf.photo.show(emptyList())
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

    /** Opens on the photo behind the answer. A leaf with two photos gets a switch between them. */
    fun leaf(photos: List<LeafPhoto>, row: LiveLeafRow) {
        leaf.viewSwitch.clearOnButtonCheckedListeners()
        leaf.viewSwitch.isVisible = photos.size > 1
        val first = row.view.coerceIn(photos.indices)
        leaf.viewSwitch.check(if (first == 0) R.id.first_view else R.id.second_view)
        view(photos, first, row)
        leaf.viewSwitch.addOnButtonCheckedListener { _, button, checked ->
            if (checked) view(photos, if (button == R.id.first_view) 0 else 1, row)
        }
    }

    private fun view(photos: List<LeafPhoto>, index: Int, row: LiveLeafRow) {
        val photo = photos.getOrNull(index) ?: return
        reset()
        shownView = index
        // The answer belongs to one photo, and so do its highlights.
        val answer = row.answer?.takeIf { index == row.view && row.certain && !it.isHealthy }
        leaf.explain.isVisible = answer != null
        display = scope.launch {
            if (show(leaf, photo.load, outline(photo.box, row), photo.box) == null) {
                leaf.explain.isVisible = false
                leaf.photoLabel.isVisible = false
            }
        }
        if (answer != null) bindExplain(photo, answer)
    }

    private fun bindExplain(photo: LeafPhoto, answer: AnalysisResponse) {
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
                display?.join()
                val cells = withContext(inferenceWorker) {
                    val bitmap = photo.load()?.let { decode(it) } ?: return@withContext emptyList<SensitivityCell>()
                    try {
                        LeafSensitivity.analyze(context, bitmap, photo.box, answer) { isActive }
                    } finally {
                        bitmap.recycle()
                    }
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
