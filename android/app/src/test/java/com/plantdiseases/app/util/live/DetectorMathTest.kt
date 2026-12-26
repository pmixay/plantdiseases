package com.plantdiseases.app.util.live

import com.google.common.truth.Truth.assertThat
import org.junit.Test

class DetectorMathTest {
    @Test
    fun letterboxPortraitRestoresCoordinatesOutsidePadding() {
        val transform = DetectorMath.letterbox(400, 800, 320)
        assertThat(transform.resizedWidth).isEqualTo(160)
        assertThat(transform.resizedHeight).isEqualTo(320)
        assertThat(transform.padLeft).isEqualTo(80)
        assertThat(transform.padTop).isEqualTo(0)

        val source = transform.restore(floatArrayOf(0.25f, 0f, 0.75f, 1f))
        assertThat(source.left).isWithin(0.0001f).of(0f)
        assertThat(source.top).isWithin(0.0001f).of(0f)
        assertThat(source.right).isWithin(0.0001f).of(1f)
        assertThat(source.bottom).isWithin(0.0001f).of(1f)
    }

    @Test
    fun letterboxLandscapeRestoresCenteredVerticalPadding() {
        val transform = DetectorMath.letterbox(800, 400, 320)
        assertThat(transform.resizedWidth).isEqualTo(320)
        assertThat(transform.resizedHeight).isEqualTo(160)
        assertThat(transform.padLeft).isEqualTo(0)
        assertThat(transform.padTop).isEqualTo(80)

        val source = transform.restore(floatArrayOf(0f, 0.25f, 1f, 0.75f))
        assertThat(source.left).isWithin(0.0001f).of(0f)
        assertThat(source.top).isWithin(0.0001f).of(0f)
        assertThat(source.right).isWithin(0.0001f).of(1f)
        assertThat(source.bottom).isWithin(0.0001f).of(1f)
    }

    @Test
    fun restoreClampsBoxesThatReachPastModelFrame() {
        val transform = DetectorMath.letterbox(100, 100, 320)
        val source = transform.restore(floatArrayOf(-1f, -1f, 2f, 2f))
        assertThat(source).isEqualTo(Box(0f, 0f, 1f, 1f))
    }

    @Test
    fun yoloPixelCxcywhRowsRestoreThroughLetterboxPadding() {
        val transform = DetectorMath.letterbox(800, 400, 320)
        val source = DetectorMath.restoreCxcywhPixels(transform, floatArrayOf(160f, 160f, 160f, 160f))
        assertThat(source.left).isWithin(0.0001f).of(0.25f)
        assertThat(source.top).isWithin(0.0001f).of(0f)
        assertThat(source.right).isWithin(0.0001f).of(0.75f)
        assertThat(source.bottom).isWithin(0.0001f).of(1f)
    }

    @Test
    fun decodeRowsFiltersInvalidScoresAndRestoresPixelBoxes() {
        val transform = DetectorMath.letterbox(800, 400, 320)
        val decoded = DetectorMath.decode(
            floatArrayOf(
                160f, 160f, 160f, 160f, 0.9f,
                160f, 160f, 160f, 160f, 0.34f,
                160f, 160f, 0f, 160f, 0.99f,
                Float.NaN, 160f, 160f, 160f, 0.99f,
            ),
            transform,
            scoreThreshold = 0.35f,
        )
        assertThat(decoded).containsExactly(
            LeafDetection(Box(0.25f, 0f, 0.75f, 1f), 0.9f),
        )
    }

    @Test
    fun outputContractUsesThePublishedAnchorCountAndRowsLastLayout() {
        assertThat(LeafDetector.outputShapeMatches(intArrayOf(1, 2100, 5), 320)).isTrue()
        assertThat(LeafDetector.outputShapeMatches(intArrayOf(1, 8400, 5), 640)).isTrue()
        assertThat(LeafDetector.outputShapeMatches(intArrayOf(1, 5, 2100), 320)).isFalse()
        assertThat(LeafDetector.outputShapeMatches(intArrayOf(2100, 5), 320)).isFalse()
        assertThat(LeafDetector.outputShapeMatches(intArrayOf(1, 2100, 5), 640)).isFalse()
    }

    @Test
    fun nmsKeepsHighestScoringOverlappingBoxAndIndependentBox() {
        val kept = DetectorMath.nms(
            listOf(
                LeafDetection(Box(0f, 0f, 0.6f, 0.6f), 0.8f),
                LeafDetection(Box(0.1f, 0.1f, 0.7f, 0.7f), 0.7f),
                LeafDetection(Box(0.7f, 0.7f, 1f, 1f), 0.6f),
            ),
            iouThreshold = 0.5f,
            maxDetections = 8,
        )
        assertThat(kept).containsExactly(
            LeafDetection(Box(0f, 0f, 0.6f, 0.6f), 0.8f),
            LeafDetection(Box(0.7f, 0.7f, 1f, 1f), 0.6f),
        ).inOrder()
    }

    @Test
    fun nmsHonorsMaximumDetections() {
        val detections = (0 until 5).map { index ->
            LeafDetection(Box(index / 10f, 0f, index / 10f + 0.05f, 0.05f), 1f - index / 10f)
        }
        assertThat(DetectorMath.nms(detections, 0.5f, 2)).hasSize(2)
    }
}
