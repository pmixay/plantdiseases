package com.plantdiseases.app.util.live

import com.plantdiseases.app.util.BlurGate
import com.plantdiseases.app.util.PilResize

/**
 * A leaf crop at the scale of the blur gate, shrunk as `server/pipeline.py:_variance_of_laplacian`
 * shrinks it: Pillow's antialiased filter and truncated sides. One unfiltered bilinear step would
 * keep the sensor noise, and noise reads as sharpness.
 */
internal class QualityView private constructor(val pixels: IntArray, val width: Int, val height: Int) {
    /** Mean luma in [0, 1]. */
    val exposure: Float
        get() {
            var sum = 0
            for (i in 0 until width * height) sum += LiveFrameAnalyzer.luma(pixels[i])
            return sum / (255f * (width * height))
        }

    companion object {
        /** [rows] reads one row of the [width] x [height] crop. */
        fun of(width: Int, height: Int, rows: PilResize.RowSource): QualityView {
            val side = maxOf(width, height)
            if (side <= BlurGate.DOWNSCALE_MAX_SIDE) return QualityView(PilResize.resize(width, height, width, height, rows), width, height)
            val scale = BlurGate.DOWNSCALE_MAX_SIDE / side.toDouble()
            val outWidth = (width * scale).toInt().coerceAtLeast(1)
            val outHeight = (height * scale).toInt().coerceAtLeast(1)
            return QualityView(PilResize.resize(width, height, outWidth, outHeight, rows), outWidth, outHeight)
        }
    }
}
