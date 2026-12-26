package com.plantdiseases.app.ui.live

import android.os.Bundle
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.isVisible
import androidx.lifecycle.lifecycleScope
import com.plantdiseases.app.R
import com.plantdiseases.app.data.repository.LiveScanStore
import com.plantdiseases.app.data.repository.PlantRepository
import com.plantdiseases.app.databinding.LiveResultPageBinding
import com.plantdiseases.app.ui.garden.DoctorChatSheet
import com.plantdiseases.app.ui.result.CreatePlantSheet
import com.plantdiseases.app.ui.result.showPlantPicker
import com.plantdiseases.app.util.Haptics
import com.plantdiseases.app.util.live.LiveComparison
import com.plantdiseases.app.util.live.LiveResultData
import com.plantdiseases.app.util.live.LiveSpecies
import com.plantdiseases.app.util.live.compareLiveScans
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The two ways on from a live verdict: into the garden, with the picker and the new-plant sheet of a
 * photo scan, and to the plant doctor. For a scan of a garden plant also the comparison with its last one.
 */
internal class LiveResultGarden(
    private val activity: AppCompatActivity,
    private val page: LiveResultPageBinding,
    private val content: LiveResultContent,
    private val plants: PlantRepository,
    private val store: LiveScanStore,
    private val passId: String,
    private val species: () -> LiveSpecies?,
    private val canInteract: () -> Boolean,
) {
    private var result: LiveResultData? = null
    private var saved = false
    private var plantId: Long? = null
    private var comparison: LiveComparison? = null

    /** Call in onCreate: a new plant still arrives after the activity and the sheet were recreated. */
    fun register() {
        activity.supportFragmentManager.setFragmentResultListener(CreatePlantSheet.REQUEST_KEY, activity) { _, plant ->
            create(plant)
        }
        page.addToGarden.setOnClickListener { pick() }
        page.askDoctor.setOnClickListener { askDoctor() }
    }

    /** Binds the finished [result]. Only a [saved] scan can belong to a plant. */
    fun show(result: LiveResultData, saved: Boolean) {
        this.result = result
        this.saved = saved
        bind(result)
        if (saved) load()
    }

    private fun bind(result: LiveResultData) {
        content.facts(page, result, comparison)
        page.actions.isVisible = result.combined.main != null
        page.addToGarden.isVisible = saved
        page.addToGarden.setText(if (plantId == null) R.string.add_to_garden else R.string.added_to_garden)
    }

    /** The saved row knows the plant: it may have been deleted since the scan was started from its page. */
    private fun load() {
        val shown = result ?: return
        activity.lifecycleScope.launch {
            val scan = store.find(passId) ?: return@launch
            val previous = scan.plantId?.let { store.previousFor(it, scan.timestamp) }
            comparison = previous?.let { withContext(Dispatchers.Default) { compareLiveScans(shown.rows, it) } }
            plantId = scan.plantId
            bind(shown)
        }
    }

    /** The species in the page's language, or the main finding, as a photo scan names its plant. */
    private fun plantTitle(result: LiveResultData) =
        content.speciesName(species()) ?: content.name(result.combined.main)

    private fun askDoctor() {
        val shown = result ?: return
        val context = LiveDoctorContext.of(passId, plantTitle(shown), shown, species()) ?: return
        if (!canInteract()) return
        Haptics.tick(activity)
        activity.lifecycleScope.launch {
            val plant = plantId?.let { plants.getPlant(it) }
            if (canInteract()) DoctorChatSheet.show(activity.supportFragmentManager, context, plant)
        }
    }

    private fun pick() {
        val shown = result ?: return
        if (!canInteract()) return
        activity.lifecycleScope.launch {
            val choices = plants.getPlantsForPicker()
            if (!canInteract()) return@launch
            activity.showPlantPicker(
                plants = choices,
                onPick = { plantId -> attach { store.attach(passId, plantId) } },
                onCreate = {
                    CreatePlantSheet.show(
                        activity.supportFragmentManager,
                        species()?.scientific,
                        species()?.common,
                        plantTitle(shown),
                    )
                },
            )
        }
    }

    private fun create(plant: Bundle) {
        val name = plant.getString(CreatePlantSheet.RESULT_NAME) ?: return
        val roomId = plant.getLong(CreatePlantSheet.RESULT_ROOM_ID, CreatePlantSheet.RESULT_ROOM_ID_UNASSIGNED)
            .takeIf { it != CreatePlantSheet.RESULT_ROOM_ID_UNASSIGNED }
        attach {
            // No new plant for a scan that was deleted in the meantime.
            if (store.find(passId) == null) return@attach false
            val plantId = plants.savePlant(
                name = name,
                species = plant.getString(CreatePlantSheet.RESULT_SPECIES),
                scientificName = plant.getString(CreatePlantSheet.RESULT_SCIENTIFIC),
                commonName = plant.getString(CreatePlantSheet.RESULT_COMMON),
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
            load()
        }
    }
}
