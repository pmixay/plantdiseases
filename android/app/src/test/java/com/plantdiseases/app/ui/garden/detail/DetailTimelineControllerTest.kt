package com.plantdiseases.app.ui.garden.detail

import android.app.Application
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.children
import androidx.core.view.descendants
import androidx.room.Room
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.data.local.AppDatabase
import com.plantdiseases.app.data.local.LiveScanCard
import com.plantdiseases.app.data.local.ScanEntity
import com.plantdiseases.app.data.repository.LiveScanHistoryItem
import com.plantdiseases.app.data.repository.PlantRepository
import com.plantdiseases.app.ui.live.LiveResultActivity
import com.plantdiseases.app.ui.live.LiveScanActivity
import java.io.File
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class DetailTimelineControllerTest {
    private val activity: AppCompatActivity =
        Robolectric.buildActivity(AppCompatActivity::class.java).setup().get()
    private val db = Room.inMemoryDatabaseBuilder(activity, AppDatabase::class.java).allowMainThreadQueries().build()
    private val container = LinearLayout(activity)
    private val timeline = DetailTimelineController(
        activity,
        PlantRepository(
            db.plantDao(),
            db.plantJournalDao(),
            db.scanDao(),
            db.plantReminderDao(),
            db.plantReminderEventDao(),
            db.chatMessageDao(),
            db.roomDao(),
            db.treatmentPlanDao(),
            db.treatmentStepDao(),
            db,
        ),
    )

    @After
    fun tearDown() = db.close()

    private fun photo(name: String, time: Long) = ScanEntity(
        imagePath = "/missing/photo.jpg",
        diseaseName = name,
        diseaseNameRu = name,
        confidence = 0.9f,
        description = "d",
        descriptionRu = "d",
        treatment = "[]",
        treatmentRu = "[]",
        prevention = "[]",
        preventionRu = "[]",
        isHealthy = false,
        timestamp = time,
        plantId = 1L,
    )

    private fun live(name: String, time: Long, uncertain: Boolean = false) = LiveScanHistoryItem(
        LiveScanCard(
            passId = "pass$time",
            timestamp = time,
            classKey = "leaf_spot",
            diseaseName = name,
            diseaseNameRu = name,
            checked = 8,
            healthy = 5,
            unresolved = 0,
            affected = 3,
            diseaseCount = 1,
            uncertain = uncertain,
            plantId = 1L,
        ),
        File("/missing/overview.jpg"),
        emptyList(),
    )

    /** The first text of each card, from the top. */
    private fun titles() = container.children.map { card ->
        (card as ViewGroup).descendants.filterIsInstance<TextView>().first().text.toString()
    }.toList()

    @Test
    fun photoScansAndLiveScansShareOneOrderNewestFirst() {
        timeline.renderTimeline(
            container,
            1L,
            listOf(photo("Photo 40", 40), photo("Photo 20", 20)),
            listOf(live("Live 30", 30, uncertain = true), live("Live 10", 10)),
        )
        assertThat(titles()).containsExactly("Photo 40", "Live 30, not certain", "Photo 20", "Live 10").inOrder()
    }

    @Test
    fun aLiveScanAloneFillsTheTimelineAndOpensItsOwnPage() {
        timeline.renderTimeline(container, 1L, emptyList(), listOf(live("Live 30", 30)))
        val card = container.children.single()
        assertThat(card.contentDescription.toString()).startsWith("Live scan: Live 30, 3 of 8 leaves")
        card.performClick()
        val page = shadowOf(activity).nextStartedActivity
        assertThat(page.component?.className).isEqualTo(LiveResultActivity::class.java.name)
        // "New scan" on that page is of the same plant.
        assertThat(page.getLongExtra(LiveScanActivity.EXTRA_PLANT_ID, -1)).isEqualTo(1L)

        timeline.renderTimeline(container, 1L, emptyList(), emptyList())
        val texts = container.descendants.filterIsInstance<TextView>().map { it.text.toString() }.toList()
        assertThat(texts).contains(activity.getString(R.string.empty_plant_scans_title))
    }
}
