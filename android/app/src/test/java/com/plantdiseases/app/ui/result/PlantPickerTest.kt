package com.plantdiseases.app.ui.result

import android.app.Application
import android.view.View
import android.view.ViewGroup
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.descendants
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.data.repository.PlantRepository
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class PlantPickerTest {
    private val activity = Robolectric.buildActivity(AppCompatActivity::class.java).setup().get()

    @Test
    fun anEmptyGardenGoesStraightToANewPlant() {
        var created = 0
        val dialog = activity.showPlantPicker(emptyList(), onPick = {}, onCreate = { created++ })
        assertThat(dialog).isNull()
        assertThat(created).isEqualTo(1)
    }

    @Test
    fun aPlantOfTheGardenIsPickedByItsRow() {
        val picked = mutableListOf<Long>()
        val plants = listOf(
            PlantRepository.PlantPickerItem(3L, "Monstera", null),
            PlantRepository.PlantPickerItem(4L, "Ficus", null),
        )
        val dialog = requireNotNull(activity.showPlantPicker(plants, onPick = { picked += it }, onCreate = {}))
        val window = requireNotNull(dialog.window).decorView as ViewGroup
        val name = window.descendants.filterIsInstance<TextView>().first { it.text.toString() == "Ficus" }
        val row = generateSequence<View>(name) { it.parent as? View }.first { it.hasOnClickListeners() }
        row.performClick()
        assertThat(picked).containsExactly(4L)
        assertThat(dialog.isShowing).isFalse()
    }
}
