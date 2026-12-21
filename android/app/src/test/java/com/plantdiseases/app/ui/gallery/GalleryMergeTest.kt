package com.plantdiseases.app.ui.gallery

import android.app.Application
import android.view.ContextThemeWrapper
import android.view.View
import android.widget.FrameLayout
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.data.local.LiveScanCard
import com.plantdiseases.app.data.model.ScanHistoryItem
import com.plantdiseases.app.data.repository.LiveScanHistoryItem
import java.io.File
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class GalleryMergeTest {
    private fun live(time: Long, key: String?, affected: Int = 0, healthy: Int = 0) = LiveScanHistoryItem(
        LiveScanCard(
            passId = "pass$time",
            timestamp = time,
            classKey = key,
            diseaseName = "Leaf spot",
            diseaseNameRu = "Пятнистость листьев",
            checked = 8,
            healthy = healthy,
            unresolved = 8 - affected - healthy,
            affected = affected,
            diseaseCount = if (affected > 0) 1 else 0,
        ),
        File("/missing/overview.jpg"),
        List(8) { File("/missing/leaf_$it.jpg") },
    )

    private fun photo(time: Long) = ScanHistoryItem(
        id = time,
        imagePath = "/missing/photo.jpg",
        diseaseName = "Healthy",
        diseaseNameRu = "Здоровое",
        confidence = 0.9f,
        isHealthy = true,
        isNotAPlant = false,
        timestamp = time,
    )

    @Test
    fun bothKindsShareOneOrderAndTheFilters() {
        val merged = mergeGallery(
            listOf(photo(30), photo(10)),
            listOf(live(40, "leaf_spot", affected = 3), live(20, "healthy", healthy = 6), live(5, null)),
        )
        assertThat(merged.map { it.timestamp }).containsExactly(40L, 30L, 20L, 10L, 5L).inOrder()
        assertThat(merged.filter { it.isDiseased }.map { it.timestamp }).containsExactly(40L)
        assertThat(merged.filter { it.isHealthy }.map { it.timestamp }).containsExactly(30L, 20L, 10L)
    }

    @Test
    fun aLiveCardNamesTheVerdictAndItsShareOfLeavesWithoutAPercentage() {
        val context = ContextThemeWrapper(
            ApplicationProvider.getApplicationContext<Application>(),
            R.style.Theme_PlantDiseases,
        )
        val adapter = GalleryAdapter(onClick = {}, onDelete = {})
        adapter.submitList(listOf(GalleryItem.Live(live(40, "leaf_spot", affected = 3)), GalleryItem.Photo(photo(30))))
        assertThat(adapter.getItemViewType(0)).isNotEqualTo(adapter.getItemViewType(1))
        val holder = adapter.onCreateViewHolder(FrameLayout(context), adapter.getItemViewType(0))
        adapter.onBindViewHolder(holder, 0)
        val card = (holder as GalleryAdapter.LiveHolder).binding
        assertThat(card.liveTitle.text.toString()).isEqualTo("Leaf spot")
        assertThat(card.liveCount.text.toString()).isEqualTo("3 of 8 leaves")
        assertThat(card.liveMore.text.toString()).isEqualTo("+6")
        assertThat(card.liveMore.visibility).isEqualTo(View.VISIBLE)
        assertThat(card.root.contentDescription.toString()).startsWith("Live scan: Leaf spot, 3 of 8 leaves")
        assertThat(card.root.contentDescription.toString()).doesNotContain("%")
    }
}
