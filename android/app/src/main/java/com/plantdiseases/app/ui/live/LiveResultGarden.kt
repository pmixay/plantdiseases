package com.plantdiseases.app.ui.live

import android.os.Bundle
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.plantdiseases.app.R
import com.plantdiseases.app.data.repository.LiveScanStore
import com.plantdiseases.app.data.repository.PlantRepository
import com.plantdiseases.app.ui.result.CreatePlantSheet
import com.plantdiseases.app.ui.result.showPlantPicker
import com.plantdiseases.app.util.live.LiveSpecies
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** "Add to garden" for a saved live scan, with the picker and the new-plant sheet of a photo scan. */
internal class LiveResultGarden(
    private val activity: AppCompatActivity,
    private val plants: PlantRepository,
    private val store: LiveScanStore,
    private val passId: String,
    private val onAttached: () -> Unit,
) {
    /** Call in onCreate: a new plant still arrives after the activity and the sheet were recreated. */
    fun register() {
        activity.supportFragmentManager.setFragmentResultListener(CreatePlantSheet.REQUEST_KEY, activity) { _, result ->
            create(result)
        }
    }

    fun pick(species: LiveSpecies?, suggestedName: String) {
        activity.lifecycleScope.launch {
            activity.showPlantPicker(
                plants = plants.getPlantsForPicker(),
                onPick = { plantId -> attach { store.attach(passId, plantId) } },
                onCreate = {
                    CreatePlantSheet.show(
                        activity.supportFragmentManager,
                        species?.scientific,
                        species?.common,
                        suggestedName,
                    )
                },
            )
        }
    }

    private fun create(result: Bundle) {
        val name = result.getString(CreatePlantSheet.RESULT_NAME) ?: return
        val roomId = result.getLong(CreatePlantSheet.RESULT_ROOM_ID, CreatePlantSheet.RESULT_ROOM_ID_UNASSIGNED)
            .takeIf { it != CreatePlantSheet.RESULT_ROOM_ID_UNASSIGNED }
        attach {
            // No new plant for a scan that was deleted in the meantime.
            if (store.find(passId) == null) return@attach false
            val plantId = plants.savePlant(
                name = name,
                species = result.getString(CreatePlantSheet.RESULT_SPECIES),
                scientificName = result.getString(CreatePlantSheet.RESULT_SCIENTIFIC),
                commonName = result.getString(CreatePlantSheet.RESULT_COMMON),
                roomId = roomId,
            )
            store.attach(passId, plantId)
        }
    }

    /** An accepted choice is stored even if the page closes meanwhile. */
    private fun attach(write: suspend () -> Boolean) {
        activity.lifecycleScope.launch(start = CoroutineStart.UNDISPATCHED) {
            if (!withContext(NonCancellable) { write() }) return@launch
            Toast.makeText(activity, R.string.scan_added_to_garden, Toast.LENGTH_SHORT).show()
            onAttached()
        }
    }
}
