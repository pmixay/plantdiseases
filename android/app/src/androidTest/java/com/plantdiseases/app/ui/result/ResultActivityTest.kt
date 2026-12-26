package com.plantdiseases.app.ui.result

import android.content.Intent
import androidx.core.view.doOnLayout
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.espresso.Espresso.onView
import androidx.test.espresso.assertion.ViewAssertions.doesNotExist
import androidx.test.espresso.assertion.ViewAssertions.matches
import androidx.test.espresso.matcher.ViewMatchers.Visibility.GONE
import androidx.test.espresso.matcher.ViewMatchers.Visibility.VISIBLE
import androidx.test.espresso.matcher.ViewMatchers.isDisplayed
import androidx.test.espresso.matcher.ViewMatchers.isEnabled
import androidx.test.espresso.matcher.ViewMatchers.withEffectiveVisibility
import androidx.test.espresso.matcher.ViewMatchers.withId
import androidx.test.espresso.matcher.ViewMatchers.withText
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.google.android.material.card.MaterialCardView
import com.plantdiseases.app.PlantDiseasesApp
import com.plantdiseases.app.R
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.testutil.testScans
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.ModelFamilyPrefs
import kotlinx.coroutines.runBlocking
import org.hamcrest.Matchers.containsString
import org.hamcrest.Matchers.not
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * End-to-end UI check that a stored diagnosis renders on the result
 * screen. Seeds a scan into the app's real Room DB, launches
 * [ResultActivity] for it and asserts the diagnosis name is shown.
 * Requires an emulator/device.
 */
@RunWith(AndroidJUnit4::class)
class ResultActivityTest {

    @Before
    fun removeInterruptedTestScans() = runBlocking {
        val app = ApplicationProvider.getApplicationContext<PlantDiseasesApp>()
        val repository = testScans(app)
        listOf("ui-test-1", "ui-test-legacy-ood", "ui-test-confidence").forEach { clientScanId ->
            repository.getScanByClientScanId(clientScanId)?.let { repository.deleteScan(it.id) }
        }
    }

    private fun verifyResult(result: AnalysisResponse, checkViews: () -> Unit) {
        val app = ApplicationProvider.getApplicationContext<PlantDiseasesApp>()
        val scans = testScans(app)
        val id = runBlocking { scans.saveScan("/nonexistent-test.jpg", result) }
        try {
            val intent = Intent(app, ResultActivity::class.java).putExtra(ResultActivity.EXTRA_SCAN_ID, id)
            ActivityScenario.launch<ResultActivity>(intent).use { checkViews() }
        } finally {
            runBlocking { scans.deleteScan(id) }
        }
    }

    private val healthy = AnalysisResponse(
        classKey = "healthy",
        diseaseName = "Healthy",
        diseaseNameRu = "Здоровое растение",
        isHealthy = true,
        confidence = 0.91f,
    )

    @Test
    fun healthyAllowsGardenWithoutRecheck() {
        verifyResult(healthy) {
            onView(withId(R.id.tv_disease_name)).check(matches(isDisplayed()))
            onView(withId(R.id.btn_add_to_garden)).check(matches(withEffectiveVisibility(VISIBLE)))
            onView(withId(R.id.frontier_recheck)).check(matches(withEffectiveVisibility(GONE)))
        }
    }

    @Test
    fun nonPlantSuppressesGardenAndRecheck() {
        val rejected = AnalysisResponse(
            classKey = "not_a_plant",
            diseaseName = "Not a Plant",
            abstained = true,
            abstentionReason = "not_a_plant",
        )
        verifyResult(rejected) {
            onView(withId(R.id.tv_disease_name)).check(matches(withText(R.string.not_a_plant_diagnosis_name)))
            onView(withId(R.id.btn_add_to_garden)).check(matches(withEffectiveVisibility(GONE)))
            onView(withId(R.id.frontier_recheck)).check(matches(withEffectiveVisibility(GONE)))
        }
    }

    @Test
    fun offlineOffersOnlineUpgradeOnly() {
        verifyResult(healthy.copy(warnings = listOf("offline_aqua"), family = "aqua")) {
            onView(withId(R.id.btn_improve_online)).check(matches(withEffectiveVisibility(VISIBLE)))
            onView(withId(R.id.btn_add_to_garden)).check(matches(withEffectiveVisibility(GONE)))
            onView(withId(R.id.frontier_recheck)).check(matches(withEffectiveVisibility(GONE)))
        }
    }

    @Test
    fun uncertainUsesCachedFrontierCapability() {
        val app = ApplicationProvider.getApplicationContext<PlantDiseasesApp>()
        val original = ModelFamilyPrefs.frontierAvailable(app)
        try {
            for (available in listOf(false, true)) {
                ModelFamilyPrefs.setFrontierAvailable(app, available)
                verifyResult(healthy.copy(confidence = 0.42f, warnings = listOf("low_confidence"))) {
                    onView(withId(R.id.frontier_recheck)).check(matches(withEffectiveVisibility(VISIBLE)))
                    onView(withId(R.id.btn_frontier_recheck))
                        .check(matches(if (available) isEnabled() else not(isEnabled())))
                    onView(withId(R.id.tv_frontier_unavailable))
                        .check(matches(withEffectiveVisibility(if (available) GONE else VISIBLE)))
                }
            }
        } finally {
            ModelFamilyPrefs.setFrontierAvailable(app, original)
        }
    }

    @Test
    fun rendersStoredDiagnosisName() {
        val app = ApplicationProvider.getApplicationContext<PlantDiseasesApp>()
        val scanRepository = testScans(app)

        val scanId = runBlocking {
            scanRepository.saveScan(
                "/nonexistent-image.jpg",
                AnalysisResponse(
                    classKey = "leaf_spot",
                    diseaseName = "Leaf Spot",
                    diseaseNameRu = "Пятнистость листьев",
                    confidence = 0.77f,
                    isHealthy = false,
                    severity = "medium",
                    scanId = "ui-test-1",
                    allProbs = mapOf("leaf_spot" to 0.77f, "healthy" to 0.1f),
                ),
            )
        }

        val intent = Intent(app, ResultActivity::class.java)
            .putExtra(ResultActivity.EXTRA_SCAN_ID, scanId)

        try {
            ActivityScenario.launch<ResultActivity>(intent).use {
                val expectedName = if (LocaleHelper.isRussian(app)) "Пятнистость листьев" else "Leaf Spot"
                onView(withId(R.id.tv_disease_name)).check(matches(withText(expectedName)))
                onView(withId(R.id.tv_disease_name)).check(matches(isDisplayed()))
            }
        } finally {
            runBlocking { scanRepository.deleteScan(scanId) }
        }
    }

    @Test
    fun lowConfidenceKeepsVerdictColorAndRetakeAdvice() {
        val app = ApplicationProvider.getApplicationContext<PlantDiseasesApp>()
        val repository = testScans(app)
        for (isHealthy in listOf(true, false)) {
            val result = AnalysisResponse(
                scanId = "ui-test-confidence",
                classKey = if (isHealthy) "healthy" else "leaf_spot",
                diseaseName = if (isHealthy) "Healthy" else "Leaf Spot",
                diseaseNameRu = if (isHealthy) "Здоровое растение" else "Пятнистость листьев",
                isHealthy = isHealthy,
                confidence = if (isHealthy) 0.45f else 0.35f,
            )
            val scanId = runBlocking { repository.saveScan("/nonexistent-image.jpg", result) }
            val intent = Intent(app, ResultActivity::class.java)
                .putExtra(ResultActivity.EXTRA_SCAN_ID, scanId)
            try {
                ActivityScenario.launch<ResultActivity>(intent).use { scenario ->
                    // The card is laid out only after the Room read finishes.
                    val ready = CountDownLatch(1)
                    scenario.onActivity { activity ->
                        activity.findViewById<MaterialCardView>(R.id.card_status).doOnLayout { ready.countDown() }
                    }
                    assertTrue("Result card did not load", ready.await(5, TimeUnit.SECONDS))
                    onView(withId(R.id.tv_inline_confidence_body)).check(matches(withEffectiveVisibility(VISIBLE)))
                    onView(withId(R.id.tv_inline_confidence_body)).check(matches(withText(R.string.inline_confidence_retake)))
                    scenario.onActivity { activity ->
                        val card = activity.findViewById<MaterialCardView>(R.id.card_status)
                        val color = if (isHealthy) R.color.healthy_green_bg else R.color.disease_red_bg
                        assertEquals(activity.getColor(color), card.cardBackgroundColor.defaultColor)
                    }
                }
            } finally {
                runBlocking { repository.deleteScan(scanId) }
            }
        }
    }

    @Test
    fun missingScanIdFinishesGracefully() {
        val app = ApplicationProvider.getApplicationContext<PlantDiseasesApp>()
        val intent = Intent(app, ResultActivity::class.java)
            .putExtra(ResultActivity.EXTRA_SCAN_ID, -1L)
        // Should not crash — onCreate finishes immediately when the id is absent.
        ActivityScenario.launch<ResultActivity>(intent).use { /* no-op */ }
    }

    @Test
    fun legacyOodWarning_rendersNeutralResultAndHidesDiseaseActions() {
        val app = ApplicationProvider.getApplicationContext<PlantDiseasesApp>()
        val scanRepository = testScans(app)
        val scanId = runBlocking {
            scanRepository.saveScan(
                "/nonexistent-ood-image.jpg",
                AnalysisResponse(
                    classKey = "leaf_spot",
                    diseaseName = "Leaf Spot",
                    diseaseNameRu = "Пятнистость листьев",
                    confidence = 0.83f,
                    description = "Raw disease description must not render",
                    treatment = listOf("Disease-specific treatment must not render"),
                    warnings = listOf("nap_ood_gated"),
                    scanId = "ui-test-legacy-ood",
                    allProbs = mapOf("leaf_spot" to 0.83f, "healthy" to 0.17f),
                ),
            )
        }
        val intent = Intent(app, ResultActivity::class.java)
            .putExtra(ResultActivity.EXTRA_SCAN_ID, scanId)

        try {
            ActivityScenario.launch<ResultActivity>(intent).use {
                onView(withId(R.id.tv_disease_name)).check(matches(withText(R.string.inconclusive_diagnosis_name)))
                onView(withId(R.id.tv_disease_name)).check(matches(isDisplayed()))
                onView(withId(R.id.tv_description)).check(matches(withText(R.string.inconclusive_result_body)))
                onView(withText("Leaf Spot")).check(doesNotExist())
                onView(withText("Пятнистость листьев")).check(doesNotExist())
                onView(withText(containsString("83%"))).check(doesNotExist())
                onView(withText("Disease-specific treatment must not render")).check(doesNotExist())

                listOf(
                    R.id.tv_confidence,
                    R.id.progress_confidence,
                    R.id.tv_sticky_confidence,
                    R.id.heatmap_overlay,
                    R.id.btn_disease_appearance,
                    R.id.card_species,
                    R.id.card_alternatives,
                    R.id.card_similar_scans,
                    R.id.btn_ask_doctor,
                    R.id.btn_ask_community,
                    R.id.btn_add_to_garden,
                    R.id.btn_share,
                ).forEach { viewId ->
                    onView(withId(viewId)).check(matches(withEffectiveVisibility(GONE)))
                }
            }
        } finally {
            runBlocking { scanRepository.deleteScan(scanId) }
        }
    }
}
