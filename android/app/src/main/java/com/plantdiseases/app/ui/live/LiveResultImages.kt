package com.plantdiseases.app.ui.live

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.core.view.isVisible
import androidx.lifecycle.lifecycleScope
import com.plantdiseases.app.R
import com.plantdiseases.app.databinding.ActivityLiveResultBinding
import com.plantdiseases.app.util.live.LeafDetector
import com.plantdiseases.app.util.live.LeafSensitivity
import com.plantdiseases.app.util.live.LeafState
import com.plantdiseases.app.util.live.LiveCandidate
import com.plantdiseases.app.util.live.LiveLeafRow
import com.plantdiseases.app.util.live.LiveResultSession
import com.plantdiseases.app.util.live.SensitivityCell
import com.plantdiseases.app.util.live.VisibleLeaf
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal class LiveResultImages(
    activity: LiveResultActivity,
    private val binding: ActivityLiveResultBinding,
) {
    private val context = activity.applicationContext
    private val scope = activity.lifecycleScope
    private var display: Job? = null
    private var sensitivity: Job? = null

    /** LiveReview retains the overview JPEG without its geometry. Only detect on that image. */
    fun overview(session: LiveResultSession) {
        val bytes = session.overview
        binding.overviewCard.isVisible = bytes != null
        if (bytes == null) return
        val size = session.review.report.inputSize
        scope.launch {
            val bitmap = withContext(Dispatchers.Default) { decode(bytes) }
            if (bitmap == null) {
                binding.overviewCard.isVisible = false
                return@launch
            }
            binding.overview.show(emptyList(), bitmap)
            if (size == null) return@launch
            val boxes = withContext(inferenceWorker) {
                // A worker owns a separate bitmap since detaching the view recycles its image.
                val copy = decode(bytes) ?: return@withContext emptyList<VisibleLeaf>()
                try {
                    detect(copy, size)
                } finally {
                    copy.recycle()
                }
            }
            if (!bitmap.isRecycled) binding.overview.show(boxes, bitmap)
        }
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

    fun photo(view: LiveOverlayView, frame: LiveCandidate, state: LeafState, small: Boolean): Job = scope.launch {
        val bitmap = withContext(Dispatchers.Default) { decode(frame.jpeg, if (small) 4 else 1) }
        if (small) {
            view.isVisible = bitmap != null
        } else {
            binding.leafCard.isVisible = bitmap != null
            if (bitmap == null) binding.explain.isVisible = false
        }
        if (bitmap != null) view.show(listOf(VisibleLeaf(frame.id, frame.box, state)), bitmap)
    }

    private fun decode(bytes: ByteArray, sample: Int = 1): Bitmap? =
        try {
            // LiveFrameAnalyzer already caps the long side at 1024 px. Rows use at most 256 px.
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
        } catch (_: OutOfMemoryError) {
            null
        }

    fun reset() {
        display?.cancel()
        sensitivity?.cancel()
        binding.leafImage.show(emptyList())
        binding.leafCard.isVisible = true
        binding.explanation.text = null
        binding.explain.isEnabled = true
        binding.explain.setText(R.string.live_scan_explain)
        binding.explain.setOnClickListener(null)
    }

    fun leaf(frame: LiveCandidate, row: LiveLeafRow) {
        reset()
        display = photo(binding.leafImage, frame, row.state, small = false)
        binding.explain.isVisible = row.state == LeafState.DISEASED
        val answer = row.answer?.takeUnless { it.isHealthy } ?: return
        var shown = false
        binding.explain.setOnClickListener {
            if (shown) {
                binding.leafImage.highlight(emptyList())
                binding.explanation.text = null
                binding.explain.setText(R.string.live_scan_explain)
                shown = false
                return@setOnClickListener
            }
            binding.explanation.setText(R.string.live_scan_explaining)
            binding.explain.isEnabled = false
            sensitivity = scope.launch {
                display?.join()
                val cells = withContext(inferenceWorker) {
                    val bitmap = decode(frame.jpeg) ?: return@withContext emptyList<SensitivityCell>()
                    try {
                        LeafSensitivity.analyze(context, bitmap, frame.box, answer) { isActive }
                    } finally {
                        bitmap.recycle()
                    }
                }
                shown = cells.isNotEmpty()
                binding.explain.isVisible = shown
                binding.explain.isEnabled = true
                binding.explain.setText(R.string.live_scan_hide_map)
                binding.explanation.setText(if (shown) R.string.live_scan_map_note else R.string.live_scan_no_map)
                binding.leafImage.highlight(cells)
            }
        }
    }

    private companion object {
        // A cancelled native invocation may still be unwinding when the activity is recreated.
        private val inferenceWorker = Dispatchers.Default.limitedParallelism(1)
    }
}
