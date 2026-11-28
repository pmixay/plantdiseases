package com.plantdiseases.app.util

import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.data.model.AnalysisAbstentionReasons
import org.junit.Test

/**
 * Pure-JVM coverage of the automatic model choice: Aqua offline, Gamma by
 * default, and the frontier re-check offered only where a bigger model can help.
 */
class ModelSelectorTest {

    @Test
    fun offlineWithTheOnDeviceModelRunsAqua() {
        assertThat(ModelSelector.forScan(online = false, aquaInstalled = true)).isEqualTo(ModelFamily.AQUA)
    }

    @Test
    fun everythingElseRunsTheDefaultServerModel() {
        assertThat(ModelSelector.forScan(online = true, aquaInstalled = true)).isEqualTo(ModelFamily.GAMMA)
        assertThat(ModelSelector.forScan(online = true, aquaInstalled = false)).isEqualTo(ModelFamily.GAMMA)
        // Offline without the on-device model: the scan screen refuses the
        // capture; the selector itself never invents an unrunnable tier.
        assertThat(ModelSelector.forScan(online = false, aquaInstalled = false)).isEqualTo(ModelFamily.GAMMA)
        assertThat(ModelSelector.forScan(online = true, aquaInstalled = true)).isNotEqualTo(ModelFamily.FRONTIER)
    }

    @Test
    fun aConfidentResultIsNotOfferedFrontier() {
        assertThat(offers(confidence = 0.92f)).isFalse()
    }

    @Test
    fun uncertainResultsAreOfferedFrontier() {
        assertThat(offers(warnings = listOf("low_confidence"))).isTrue()
        assertThat(offers(warnings = listOf("very_low_confidence"))).isTrue()
        assertThat(offers(confidence = 0.42f)).isTrue() // older rows without the warning
        assertThat(offers(predictionSetSize = 2)).isTrue() // "either of these two"
        assertThat(offers(warnings = listOf("uncertain_healthy"))).isTrue()
        assertThat(offers(warnings = listOf("disease_suspected:leaf_spot"))).isTrue()
    }

    @Test
    fun anInconclusiveRejectionIsOfferedFrontier() {
        assertThat(offers(abstentionReason = AnalysisAbstentionReasons.OOD)).isTrue()
        assertThat(offers(abstentionReason = AnalysisAbstentionReasons.UNKNOWN)).isTrue()
    }

    @Test
    fun notOfferedWhereABiggerModelIsNotTheFix() {
        // A blurry photo needs a retake; a natural not-a-plant verdict stands.
        assertThat(offers(abstentionReason = AnalysisAbstentionReasons.IMAGE_QUALITY)).isFalse()
        assertThat(offers(abstentionReason = AnalysisAbstentionReasons.NOT_A_PLANT)).isFalse()
        // An offline result's upgrade is the online default model, offered separately.
        assertThat(offers(warnings = listOf("offline_aqua", "low_confidence"))).isFalse()
        // Frontier already answered this photo.
        assertThat(offers(warnings = listOf(ModelSelector.SERVED_FRONTIER_MARKER, "low_confidence"))).isFalse()
    }

    private fun offers(
        warnings: List<String> = emptyList(),
        abstentionReason: String? = null,
        confidence: Float = 0.9f,
        predictionSetSize: Int = 1,
    ) = ModelSelector.offersFrontier(warnings, abstentionReason, confidence, predictionSetSize)
}
