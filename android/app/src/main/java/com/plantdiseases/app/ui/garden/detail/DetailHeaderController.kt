package com.plantdiseases.app.ui.garden.detail

import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.bumptech.glide.Glide
import com.google.android.material.bottomsheet.BottomSheetDialog
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.imageview.ShapeableImageView
import com.google.android.material.shape.CornerFamily
import com.google.android.material.shape.ShapeAppearanceModel
import com.google.android.material.tabs.TabLayout
import com.plantdiseases.app.R
import com.plantdiseases.app.data.local.PlantEntity
import com.plantdiseases.app.data.local.PlantJournalEntity
import com.plantdiseases.app.data.local.ScanEntity
import com.plantdiseases.app.data.repository.PlantRepository
import com.plantdiseases.app.ui.garden.PlantHealthUi
import com.plantdiseases.app.ui.garden.ReminderScheduleSheet
import com.plantdiseases.app.util.Haptics
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.PlantHealth
import com.plantdiseases.app.util.localizedSpeciesName
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Header / actions controller: the plain title header, the four-tile action row
 * (+ "More" sheet), the tab strip, the care-logging dialogs, the
 * post-care reminder reschedule, and the delete-plant confirmation. Camera /
 * cover-pick stay in the Activity (lifecycle-bound launchers); this controller
 * triggers them via the [onRequestNewScan] callback.
 */
class DetailHeaderController(
    private val activity: AppCompatActivity,
    private val plantRepository: PlantRepository,
    private val onReload: () -> Unit,
    private val onRequestNewScan: () -> Unit,
    private val onChooseCover: () -> Unit,
    private val onOpenHero: (PlantEntity, List<ScanEntity>) -> Unit,
) {

    private var plantId: Long = -1L
    private var currentPlant: PlantEntity? = null

    fun bind(plantId: Long, currentPlant: PlantEntity?) {
        this.plantId = plantId
        this.currentPlant = currentPlant
    }

    fun buildHeader(
        plant: PlantEntity,
        scans: List<ScanEntity>,
        journal: List<PlantJournalEntity>,
        health: PlantHealth.Verdict,
        roomName: String?,
    ): View {
        // Cover photo (user-picked first, latest-scan image second) stays a
        // rounded image; with neither, the header is just the title block.
        val coverSrc: String? = plant.coverPhotoUri
            ?: scans.maxByOrNull { it.timestamp }?.imagePath
        val outer = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = 12.dp() }
        }
        val editCover = ImageButton(activity).apply {
            setImageResource(R.drawable.ic_gallery)
            contentDescription = activity.getString(R.string.cover_photo_set)
            setBackgroundResource(R.drawable.bg_icon_circle)
            setColorFilter(activity.getColor(R.color.on_surface))
            setOnClickListener { onChooseCover() }
        }
        if (coverSrc != null) {
            val cover = ShapeableImageView(activity).apply {
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    160.dp(),
                )
                scaleType = ImageView.ScaleType.CENTER_CROP
                shapeAppearanceModel = ShapeAppearanceModel.builder()
                    .setAllCorners(CornerFamily.ROUNDED, activity.resources.getDimension(R.dimen.radius_lg))
                    .build()
                isClickable = true
                setOnClickListener { onOpenHero(plant, scans) }
            }
            Glide.with(activity).load(coverSrc).into(cover)
            cover.contentDescription = plant.name
            val coverFrame = FrameLayout(activity)
            coverFrame.addView(cover)
            val buttonParams = FrameLayout.LayoutParams(48.dp(), 48.dp(), Gravity.BOTTOM or Gravity.END).apply {
                marginEnd = 10.dp()
                bottomMargin = 10.dp()
            }
            coverFrame.addView(editCover, buttonParams)
            outer.addView(coverFrame)
        }
        val body = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(4.dp(), 16.dp(), 4.dp(), 0)
        }
        val nameRow = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL }
        nameRow.addView(
            TextView(activity).apply {
                layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
                text = plant.name
                textSize = 30f
                setTextColor(activity.getColor(R.color.on_surface))
                typeface = android.graphics.Typeface.create("sans-serif-black", android.graphics.Typeface.NORMAL)
                letterSpacing = -0.02f
                maxLines = 2
                ellipsize = android.text.TextUtils.TruncateAt.END
            },
        )
        if (coverSrc == null) nameRow.addView(editCover, 48.dp(), 48.dp())
        body.addView(nameRow)
        body.addView(
            TextView(activity).apply {
                text = localizedSpeciesName(
                    plant.scientificName,
                    plant.commonName ?: plant.species,
                    LocaleHelper.isRussian(activity),
                ) ?: activity.getString(R.string.plant_species_unknown)
                textSize = 15f
                setTextColor(activity.getColor(R.color.on_surface))
                maxLines = 1
                ellipsize = android.text.TextUtils.TruncateAt.END
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = 4.dp() }
            },
        )
        if (roomName != null) {
            body.addView(
                TextView(activity).apply {
                    text = roomName
                    textSize = 14f
                    maxLines = 1
                    ellipsize = android.text.TextUtils.TruncateAt.END
                    setTextColor(activity.getColor(R.color.on_surface_secondary))
                    setPadding(0, 6.dp(), 0, 0)
                    setCompoundDrawablesRelativeWithIntrinsicBounds(R.drawable.ic_room, 0, 0, 0)
                    compoundDrawablePadding = 6.dp()
                    gravity = Gravity.CENTER_VERTICAL
                },
            )
        }
        val healthLabel = activity.getString(PlantHealthUi.labelRes(health))
        body.addView(
            TextView(activity).apply {
                text = when {
                    health.scanCount == 0 -> healthLabel
                    health.score != null -> activity.getString(R.string.plant_health_header_score, healthLabel, health.score)
                    else -> activity.getString(R.string.plant_health_header_status, healthLabel)
                }
                textSize = 13f
                setTextColor(activity.getColor(R.color.on_surface))
                typeface = android.graphics.Typeface.create("sans-serif-medium", android.graphics.Typeface.NORMAL)
                setBackgroundResource(R.drawable.bg_stat_pill)
                setPadding(12.dp(), 6.dp(), 12.dp(), 6.dp())
                val icon = androidx.core.content.ContextCompat.getDrawable(activity, R.drawable.ic_healthy)?.mutate()
                icon?.setTint(activity.getColor(PlantHealthUi.colorRes(health.status)))
                icon?.setBounds(0, 0, 16.dp(), 16.dp())
                setCompoundDrawablesRelative(icon, null, null, null)
                compoundDrawablePadding = 6.dp()
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = 12.dp() }
            },
        )
        val stats = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = 14.dp() }
        }
        val counters = listOf(
            R.plurals.scan_count to scans.size,
            R.plurals.plant_entry_count to journal.size,
            R.plurals.plant_watering_count to journal.count { it.type == PlantRepository.JournalType.WATERING.value },
        ).filter { it.second > 0 }
        counters.forEachIndexed { index, (label, count) ->
            val text = activity.resources.getQuantityString(label, count, count)
            stats.addView(activity.statPill(text, index < counters.lastIndex))
        }
        if (counters.isNotEmpty()) body.addView(stats)
        outer.addView(body)
        return outer
    }

    /** Single-row action strip with the three most-used actions
     *  (Water, Note, Photo) plus a More tile that opens a sheet
     *  for the rarer logs (Fertilise, Prune, Repot, Mist) and
     *  Reminders. Eight chips on screen at once was overwhelming;
     *  this collapses to four equal tiles. */
    fun buildActionRow(): View = activity.actionRow(
        listOf(
            ActionSpec(R.string.log_watering, R.drawable.ic_watering) { showWateringDialog() },
            ActionSpec(R.string.add_note, R.drawable.ic_note_pencil) { showNoteDialog() },
            ActionSpec(R.string.tab_scan, R.drawable.ic_scan, R.string.new_scan) { onRequestNewScan() },
            ActionSpec(R.string.action_more, R.drawable.ic_more_horiz) { showMoreActionsSheet() },
        ),
    ).apply {
        (layoutParams as LinearLayout.LayoutParams).topMargin = 12.dp()
    }

    /** Bottom sheet for the secondary care actions (and Reminders).
     *  Each row launches the same dialog the previous chip launched
     *  inline; this just defers the visual weight until the user
     *  needs it. */
    private fun showMoreActionsSheet() {
        val plant = currentPlant ?: return
        val items = listOf(
            ActionSpec(R.string.reminders, R.drawable.ic_clock) {
                ReminderScheduleSheet.show(activity.supportFragmentManager, plant)
            },
            ActionSpec(R.string.log_fertilising, R.drawable.ic_treatment) {
                showLogDialog(JournalAction.FERTILISE)
            },
            ActionSpec(R.string.log_pruning, R.drawable.ic_note_pencil) {
                showLogDialog(JournalAction.PRUNE)
            },
            ActionSpec(R.string.log_repotting, R.drawable.ic_garden) {
                showLogDialog(JournalAction.REPOT)
            },
            ActionSpec(R.string.log_misting, R.drawable.ic_watering) {
                showLogDialog(JournalAction.MIST)
            },
        )
        val sheet = BottomSheetDialog(activity)
        val container = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(8.dp(), 8.dp(), 8.dp(), 18.dp())
        }
        container.addView(
            TextView(activity).apply {
                text = activity.getString(R.string.action_more_title)
                textSize = 20f
                setTextColor(activity.getColor(R.color.on_surface))
                typeface = android.graphics.Typeface.create("sans-serif-medium", android.graphics.Typeface.NORMAL)
                setPadding(16.dp(), 8.dp(), 16.dp(), 10.dp())
            },
        )
        items.forEach { spec ->
            container.addView(
                LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    isClickable = true
                    foreground = activity.selectable()
                    setPadding(16.dp(), 8.dp(), 16.dp(), 8.dp())
                    addView(
                        ImageView(activity).apply {
                            setImageResource(spec.iconRes)
                            setColorFilter(activity.getColor(R.color.primary))
                            setBackgroundResource(R.drawable.bg_icon_circle)
                            setPadding(9.dp(), 9.dp(), 9.dp(), 9.dp())
                            layoutParams = LinearLayout.LayoutParams(40.dp(), 40.dp())
                        },
                    )
                    addView(
                        TextView(activity).apply {
                            text = activity.getString(spec.labelRes)
                            textSize = 16f
                            setTextColor(activity.getColor(R.color.on_surface))
                            layoutParams = LinearLayout.LayoutParams(
                                LinearLayout.LayoutParams.MATCH_PARENT,
                                LinearLayout.LayoutParams.WRAP_CONTENT,
                            ).apply { marginStart = 16.dp() }
                        },
                    )
                    setOnClickListener {
                        Haptics.tick(activity)
                        sheet.dismiss()
                        spec.onClick()
                    }
                },
            )
        }
        sheet.setContentView(container)
        sheet.show()
    }

    private enum class JournalAction(
        val titleRes: Int,
        val hintRes: Int,
        val iconRes: Int,
    ) {
        FERTILISE(R.string.log_fertilising, R.string.fertilising_hint, R.drawable.ic_garden),
        PRUNE(R.string.log_pruning, R.string.pruning_hint, R.drawable.ic_garden),
        REPOT(R.string.log_repotting, R.string.repotting_hint, R.drawable.ic_garden),
        MIST(R.string.log_misting, R.string.misting_hint, R.drawable.ic_watering),
    }

    private fun showLogDialog(kind: JournalAction) {
        showJournalEditor(activity, kind.titleRes, kind.hintRes, kind.iconRes, allowEmpty = true) { raw ->
            activity.lifecycleScope.launch(start = CoroutineStart.UNDISPATCHED) {
                val rescheduledDays = withContext(NonCancellable) {
                    when (kind) {
                        JournalAction.FERTILISE -> plantRepository.addFertilising(plantId, raw)
                        JournalAction.PRUNE -> plantRepository.addPruning(plantId, raw)
                        JournalAction.REPOT -> plantRepository.addRepotting(plantId, raw)
                        JournalAction.MIST -> plantRepository.addMisting(plantId, raw)
                    }
                    if (kind == JournalAction.FERTILISE) {
                        rescheduleReminderAfterCare(
                            com.plantdiseases.app.worker.PlantReminderWorker.TYPE_FERTILIZE,
                        )
                    } else {
                        null
                    }
                }
                if (!activity.isFinishing && !activity.isDestroyed) {
                    rescheduledDays?.let(::showRescheduledToast)
                    onReload()
                }
            }
        }
    }

    fun buildTabs(
        parent: LinearLayout,
        overviewContainer: () -> LinearLayout,
        careContainer: () -> LinearLayout,
        lunarContainer: () -> LinearLayout,
        galleryContainer: () -> LinearLayout,
    ): TabLayout {
        val tabLayout = activity.layoutInflater.inflate(R.layout.detail_tabs, parent, false) as TabLayout
        tabLayout.apply {
            addTab(newTab().setText(R.string.plant_tab_overview))
            addTab(newTab().setText(R.string.plant_tab_care))
            addTab(newTab().setText(R.string.plant_tab_lunar).setContentDescription(R.string.lunar_title))
            addTab(newTab().setText(R.string.plant_tab_gallery))
            addOnTabSelectedListener(object : TabLayout.OnTabSelectedListener {
                override fun onTabSelected(tab: TabLayout.Tab) {
                    overviewContainer().visibility = if (tab.position == 0) View.VISIBLE else View.GONE
                    careContainer().visibility = if (tab.position == 1) View.VISIBLE else View.GONE
                    lunarContainer().visibility = if (tab.position == 2) View.VISIBLE else View.GONE
                    galleryContainer().visibility = if (tab.position == 3) View.VISIBLE else View.GONE
                }

                override fun onTabUnselected(tab: TabLayout.Tab) {}
                override fun onTabReselected(tab: TabLayout.Tab) {}
            })
        }
        return tabLayout
    }

    fun showNoteDialog() = showJournalEditor(
        activity,
        titleRes = R.string.add_note,
        hintRes = R.string.note_hint,
        iconRes = R.drawable.ic_note_pencil,
    ) { text ->
        activity.lifecycleScope.launch(start = CoroutineStart.UNDISPATCHED) {
            withContext(NonCancellable) { plantRepository.addNote(plantId, text) }
            if (!activity.isFinishing && !activity.isDestroyed) onReload()
        }
    }

    fun showWateringDialog() = showJournalEditor(
        activity,
        titleRes = R.string.log_watering,
        hintRes = R.string.watering_hint,
        iconRes = R.drawable.ic_watering,
        allowEmpty = true,
    ) { text ->
        activity.lifecycleScope.launch(start = CoroutineStart.UNDISPATCHED) {
            val rescheduledDays = withContext(NonCancellable) {
                plantRepository.addWatering(plantId, text)
                rescheduleReminderAfterCare(
                    com.plantdiseases.app.worker.PlantReminderWorker.TYPE_WATERING,
                )
            }
            if (!activity.isFinishing && !activity.isDestroyed) {
                rescheduledDays?.let(::showRescheduledToast)
                onReload()
            }
        }
    }

    /**
     * "Mark watered/fertilised now" semantics: when the user logs the care
     * action by hand AND a matching reminder is enabled, push the periodic
     * schedule out so the next notification lands a full interval from now
     * — not on the stale cadence the morning after they already did the
     * work. No-op when the plant has no enabled reminder of this type.
     */
    private suspend fun rescheduleReminderAfterCare(type: String): Int? {
        val plant = currentPlant ?: return null
        val reminder = plantRepository.getReminders(plant.id)
            .firstOrNull { it.type == type && it.enabled } ?: return null
        com.plantdiseases.app.util.ReminderManager.rescheduleAfterCare(
            context = activity.applicationContext,
            plantId = plant.id,
            plantName = plant.name,
            type = reminder.type,
            intervalDays = reminder.intervalDays,
            hour = reminder.hour,
            minute = reminder.minute,
            reminderId = reminder.id,
        )
        return reminder.intervalDays
    }

    private fun showRescheduledToast(intervalDays: Int) {
        Toast.makeText(
            activity,
            activity.resources.getQuantityString(
                R.plurals.care_reminder_rescheduled,
                intervalDays,
                intervalDays,
            ),
            Toast.LENGTH_SHORT,
        ).show()
    }

    fun confirmDeletePlant() {
        val plant = currentPlant ?: return
        MaterialAlertDialogBuilder(activity)
            .setTitle(plant.name)
            .setMessage(R.string.delete_plant_confirm)
            .setNegativeButton(R.string.cancel, null)
            .setPositiveButton(R.string.delete) { _, _ ->
                val appContext = activity.applicationContext
                activity.lifecycleScope.launch(start = CoroutineStart.UNDISPATCHED) {
                    withContext(NonCancellable) {
                        com.plantdiseases.app.util.ReminderManager.cancelAll(
                            appContext,
                            plant.id,
                            // Generic reminders cancel by row id — fetch
                            // before the CASCADE delete wipes them.
                            plantRepository.getReminders(plant.id),
                        )
                        plantRepository.deletePlant(plant.id)
                    }
                    if (!activity.isDestroyed) {
                        Toast.makeText(
                            activity,
                            R.string.plant_deleted,
                            Toast.LENGTH_SHORT,
                        ).show()
                        activity.finish()
                    }
                }
            }
            .show()
    }

    private fun Int.dp(): Int = dp(activity)
}
