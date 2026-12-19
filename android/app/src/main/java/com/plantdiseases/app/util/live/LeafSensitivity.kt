package com.plantdiseases.app.util.live

import android.content.Context
import android.graphics.Bitmap
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.util.AquaClassifier
import com.plantdiseases.app.util.BlurGate
import com.plantdiseases.app.util.PilResize
import java.util.concurrent.CancellationException
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.roundToInt

/** Coordinates refer to the full reviewed JPEG. Strength is a change in Aqua score. */
internal data class SensitivityCell(val box: Box, val strength: Float)

/**
 * Optional post-review illustration of Aqua's sensitivity to hiding part of the leaf.
 * The cells cannot identify lesions or severity and never affect a diagnosis or ledger.
 * All probes run on a private scratch image, with no network or disk writes.
 */
internal object LeafSensitivity {
    private const val GRID = 3
    private const val MAX_HIGHLIGHTS = 2
    private const val MIN_DROP = 0.08f
    private const val NOISE_MARGIN = 0.05f

    /** Run on a worker with a private decoded copy of the selected frame. Caller owns [frame]. */
    fun analyze(
        context: Context,
        frame: Bitmap,
        box: Box,
        answer: AnalysisResponse,
        isActive: () -> Boolean = { true },
    ): List<SensitivityCell> {
        if (!isActive() || frame.isRecycled || !eligible(answer, box, frame.width, frame.height)) return emptyList()
        val target = answer.classKey ?: return emptyList()
        return try {
            val left = (box.left * frame.width).toInt()
            val top = (box.top * frame.height).toInt()
            val w = ceil(box.right * frame.width).toInt() - left
            val h = ceil(box.bottom * frame.height).toInt() - top
            val pixels = IntArray(w * h)
            frame.getPixels(pixels, 0, w, left, top, w, h)
            if (!usable(pixels, w, h) || !isActive()) return emptyList()
            val aqua = AquaClassifier.create(context.applicationContext) ?: return emptyList()
            try {
                if (aqua.classNames.toSet() != CANONICAL_ANALYSIS_CLASS_KEYS) return emptyList()
                val scratch = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                try {
                    probe(pixels, w, h, box, target, isActive) { rgb ->
                        scratch.setPixels(rgb, 0, w, 0, 0, w, h)
                        aqua.classify(scratch)
                    }
                } finally {
                    scratch.recycle()
                }
            } finally {
                aqua.close()
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            emptyList()
        } catch (_: OutOfMemoryError) {
            emptyList()
        }
    }

    internal fun eligible(answer: AnalysisResponse, box: Box, width: Int, height: Int): Boolean =
        !answer.isHealthy &&
            answer.canConfirmLeaf(box) &&
            answer.detection?.let { it.imageWidth == width && it.imageHeight == height } == true

    internal fun usable(pixels: IntArray, w: Int, h: Int): Boolean {
        if (w !in 1..1024 || h !in 1..1024 || pixels.size != w * h) return false
        val scale = minOf(1f, BlurGate.DOWNSCALE_MAX_SIDE.toFloat() / maxOf(w, h))
        val width = (w * scale).roundToInt().coerceAtLeast(1)
        val height = (h * scale).roundToInt().coerceAtLeast(1)
        val scaled = PilResize.resize(pixels, w, h, width, height)
        val luma = scaled.sumOf { (77 * (it shr 16 and 255) + 150 * (it shr 8 and 255) + 29 * (it and 255)) shr 8 }
        return Quality(
            minOf(w, h),
            BlurGate.laplacianVariance(scaled, width, height),
            luma / (255f * scaled.size),
        ).usable
    }

    /** At most 12 inferences. Recheck the strongest two responses with a smaller, local mask. */
    internal fun probe(
        pixels: IntArray,
        w: Int,
        h: Int,
        box: Box,
        target: String,
        isActive: () -> Boolean,
        classify: (IntArray) -> AquaClassifier.Prediction,
    ): List<SensitivityCell> {
        if (!box.valid || w !in GRID..1024 || h !in GRID..1024 || pixels.size != w * h) return emptyList()
        if (!isActive() || target !in CANONICAL_ANALYSIS_CLASS_KEYS || target == "healthy" || target == "not_a_plant") return emptyList()
        val baseline = classify(pixels).score(target) ?: return emptyList()
        if (baseline < 0.75f) return emptyList()

        val scratch = pixels.copyOf()
        val fill = Patch(0, 0, w, h).average(pixels, w)
        val patches = List(GRID * GRID) {
            val col = it % GRID
            val row = it / GRID
            Patch(col * w / GRID, row * h / GRID, (col + 1) * w / GRID, (row + 1) * h / GRID)
        }
        fun drop(patch: Patch, color: Int): Float? {
            if (!isActive()) return null
            pixels.copyInto(scratch)
            for (row in patch.top until patch.bottom) {
                scratch.fill(color, row * w + patch.left, row * w + patch.right)
            }
            return baseline - (classify(scratch).score(target) ?: return null)
        }
        val drops = patches.map { drop(it, fill) ?: return emptyList() }
        val floor = maxOf(MIN_DROP, drops.sorted()[drops.size / 2] + NOISE_MARGIN)
        val cells = mutableListOf<SensitivityCell>()
        val ranked = patches.indices.sortedByDescending { drops[it] }.take(MAX_HIGHLIGHTS)
        for (index in ranked) {
            if (drops[index] < floor) break
            val patch = patches[index].inset()
            val repeated = drop(patch, patch.average(pixels, w)) ?: return emptyList()
            if (repeated >= floor) {
                cells += SensitivityCell(patches[index].normalized(box, w, h), minOf(drops[index], repeated))
            }
        }
        return if (isActive()) cells else emptyList()
    }

    private fun AquaClassifier.Prediction.score(target: String): Float? {
        if (outOfDistribution || probabilities.keys != CANONICAL_ANALYSIS_CLASS_KEYS) return null
        if (probabilities.values.any { it !in 0f..1f } || abs(probabilities.values.sum() - 1f) > 0.0001f) return null
        if (probabilities.getValue("not_a_plant") >= probabilities.values.max()) return null
        return probabilities[target]
    }

    private data class Patch(val left: Int, val top: Int, val right: Int, val bottom: Int) {
        fun average(pixels: IntArray, stride: Int): Int {
            var red = 0
            var green = 0
            var blue = 0
            for (y in top until bottom) {
                for (x in left until right) {
                    val pixel = pixels[y * stride + x]
                    red += pixel shr 16 and 255
                    green += pixel shr 8 and 255
                    blue += pixel and 255
                }
            }
            val n = (right - left) * (bottom - top)
            return (255 shl 24) or (red / n shl 16) or (green / n shl 8) or (blue / n)
        }

        fun inset(): Patch {
            val dx = (right - left) / 8
            val dy = (bottom - top) / 8
            return Patch(left + dx, top + dy, right - dx, bottom - dy)
        }

        fun normalized(box: Box, width: Int, height: Int) = Box(
            box.left + box.width * (left.toFloat() / width),
            box.top + box.height * (top.toFloat() / height),
            box.left + box.width * (right.toFloat() / width),
            box.top + box.height * (bottom.toFloat() / height),
        )
    }
}
