package com.plantdiseases.app.ui.garden

import android.content.Intent
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.descendants
import com.google.android.material.bottomsheet.BottomSheetDialog
import com.google.android.material.tabs.TabLayout
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.data.local.PlantEntity
import com.plantdiseases.app.testutil.awaitOnMainLooper
import com.plantdiseases.app.ui.camera.CameraFragment
import kotlinx.coroutines.runBlocking
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class PlantDetailNavigationTest {
    @Test
    fun freshPlantHidesCountersAndOpensItsOwnCamera() {
        val room = Robolectric.buildActivity(RoomDetailActivity::class.java).create().get()
        val plant = PlantEntity(name = "Monstera")
        val id = runBlocking { room.database.plantDao().insert(plant) }
        room.openCreatedPlant(id, null, RoomDetailActivity.UNASSIGNED_ID)
        val intent = shadowOf(room).nextStartedActivity
        assertThat(intent.getLongExtra(PlantDetailActivity.EXTRA_PLANT_ID, -1)).isEqualTo(id)
        val detail = Robolectric.buildActivity(PlantDetailActivity::class.java, intent).create().start().get()
        val content = detail.findViewById<LinearLayout>(R.id.detail_content)
        awaitOnMainLooper { content.descendants.any { it is TabLayout } }
        val labels = content.descendants.filterIsInstance<TextView>().map { it.text.toString() }.toList()
        assertThat(labels).contains(detail.getString(R.string.plant_status_no_scans))
        assertThat(labels).doesNotContain("0")
        val tabs = content.descendants.filterIsInstance<TabLayout>().first()
        assertThat(tabs.tabCount).isEqualTo(4)
        assertThat(tabs.getTabAt(2)?.contentDescription).isEqualTo(detail.getString(R.string.lunar_title))
        content.descendants.first { it.contentDescription == detail.getString(R.string.new_scan) }.performClick()
        val camera = shadowOf(detail).nextStartedActivity
        assertThat(camera.component?.className).isEqualTo(PlantScanActivity::class.java.name)
        assertThat(camera.getLongExtra(CameraFragment.ARG_PLANT_ID, -1)).isEqualTo(id)
        assertThat(camera.getStringExtra(CameraFragment.ARG_PLANT_NAME)).isEqualTo(plant.name)
    }

    @Test
    fun doctorChatKeepsTheMaterialSheetCornersWhenExpanded() {
        val activity = Robolectric.buildActivity(RoomDetailActivity::class.java).create().start().get()
        val manager = activity.supportFragmentManager
        DoctorChatSheet.show(manager, PlantEntity(id = 1, name = "Monstera"))
        manager.executePendingTransactions()
        val chat = manager.fragments.filterIsInstance<DoctorChatSheet>().single()
        val dialog = chat.requireDialog() as BottomSheetDialog
        assertThat(dialog.behavior.isShouldRemoveExpandedCorners).isFalse()
        assertThat(chat.requireView().background).isNull()
        assertThat(chat.requireView().findViewById<TextView>(R.id.chat_plant_name).text.toString()).isEqualTo("Monstera")
        chat.dismissNow()
    }

    @Test
    fun addingFromGardenPlacesTheChosenRoomBehindTheNewPlant() {
        val activity = Robolectric.buildActivity(RoomDetailActivity::class.java, Intent()).create().get()
        activity.openCreatedPlant(92L, 17L)
        val detail = shadowOf(activity).nextStartedActivity
        val room = shadowOf(activity).nextStartedActivity
        assertThat(detail.getLongExtra(PlantDetailActivity.EXTRA_PLANT_ID, -1)).isEqualTo(92L)
        assertThat(room.getLongExtra(RoomDetailActivity.EXTRA_ROOM_ID, -1)).isEqualTo(17L)
    }
}
