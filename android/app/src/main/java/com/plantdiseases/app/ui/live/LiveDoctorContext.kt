package com.plantdiseases.app.ui.live

import android.os.Bundle
import com.plantdiseases.app.data.local.PlantEntity
import com.plantdiseases.app.data.model.AnyMapSerializer
import com.plantdiseases.app.util.AppJson
import com.plantdiseases.app.util.live.LiveResultData
import com.plantdiseases.app.util.live.LiveSpecies

/**
 * What the AI Plant Doctor is told about one live scan. It travels in the chat sheet's
 * arguments, so a sheet restored by the system still talks about the same scan.
 */
internal class LiveDoctorContext(
    val passId: String,
    /** Names the plant under the sheet's header while the scan is not in the garden. */
    val title: String,
    private val finding: Map<String, Any?>,
) {
    fun diagnosis(plant: PlantEntity?): Map<String, Any?> {
        if (plant == null) return finding
        val species = plant.scientificName ?: plant.species ?: finding[SPECIES]
        return finding + mapOf(PLANT_NAME to plant.name, SPECIES to species)
    }

    fun toBundle() = Bundle().apply {
        putString(ARG_PASS, passId)
        putString(ARG_TITLE, title)
        putString(ARG_FINDING, AppJson.encodeToString(AnyMapSerializer, finding))
    }

    companion object {
        private const val ARG_PASS = "arg_live_pass"
        private const val ARG_TITLE = "arg_live_title"
        private const val ARG_FINDING = "arg_live_finding"
        private const val PLANT_NAME = "plant_name"
        private const val SPECIES = "species"
        private val BANDS = listOf("upper_leaves", "middle_leaves", "lower_leaves")

        fun from(arguments: Bundle?): LiveDoctorContext? {
            val passId = arguments?.getString(ARG_PASS) ?: return null
            val finding = arguments.getString(ARG_FINDING) ?: return null
            return LiveDoctorContext(
                passId,
                arguments.getString(ARG_TITLE).orEmpty(),
                AppJson.decodeFromString(AnyMapSerializer, finding),
            )
        }

        /** Null without a verdict: an unclear scan is no context for the doctor, as on a photo scan. */
        fun of(passId: String, title: String, data: LiveResultData, species: LiveSpecies?): LiveDoctorContext? {
            val result = data.combined
            val main = result.main ?: return null
            val count = if (main.isHealthy) result.healthy else result.diseases.first().count
            return LiveDoctorContext(
                passId,
                title,
                mapOf(
                    "class_name" to main.classKey,
                    "disease_name" to main.diseaseName,
                    "confidence" to main.confidence.toDouble(),
                    "severity" to main.severity,
                    "is_healthy" to main.isHealthy,
                    // The server passes only short lower-case tokens on to the doctor, and only in this list.
                    "warnings" to listOfNotNull(
                        "live_scan_of_several_leaves",
                        "leaves_with_this_finding:${count}_of_${result.checked}",
                        "leaves_not_judged:${result.unresolved}".takeIf { result.unresolved > 0 },
                        data.band?.let { "damage_mostly_on:${BANDS[it]}" },
                        "finding_not_certain".takeIf { result.uncertain },
                    ),
                    PLANT_NAME to title,
                    SPECIES to (species?.scientific ?: species?.common),
                ),
            )
        }
    }
}
