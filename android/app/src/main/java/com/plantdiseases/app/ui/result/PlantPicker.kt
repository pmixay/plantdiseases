package com.plantdiseases.app.ui.result

import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.widget.NestedScrollView
import com.bumptech.glide.Glide
import com.bumptech.glide.load.DecodeFormat
import com.bumptech.glide.load.resource.bitmap.CenterCrop
import com.bumptech.glide.load.resource.bitmap.RoundedCorners
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.plantdiseases.app.R
import com.plantdiseases.app.data.repository.PlantRepository
import com.plantdiseases.app.ui.common.dpx
import com.plantdiseases.app.ui.common.sectionRow

/**
 * "Add to garden" for a photo scan and for a live scan: one of [plants], or a new one. An empty
 * garden has nothing to pick, so it goes straight to [onCreate] and there is no dialog.
 */
internal fun AppCompatActivity.showPlantPicker(
    plants: List<PlantRepository.PlantPickerItem>,
    onPick: (Long) -> Unit,
    onCreate: () -> Unit,
): AlertDialog? {
    if (plants.isEmpty()) {
        onCreate()
        return null
    }
    lateinit var dialog: AlertDialog
    val column = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dpx(20), dpx(4), dpx(20), dpx(4))
    }
    column.addView(
        TextView(this).apply {
            text = getString(R.string.add_to_garden_hint)
            textSize = 13f
            setTextColor(getColor(R.color.on_surface))
            setPadding(0, 0, 0, dpx(12))
        },
    )
    plants.forEach { item ->
        // Only pass a thumb loader when there's a real photo — sectionRow
        // skips its own icon padding/tint whenever thumb is non-null (a
        // photo needs neither), so a plant with no photo must get
        // thumb = null and fall through to sectionRow's own tinted
        // fallback icon rather than an untinted ic_garden that renders
        // as a near-invisible white outline on the pale icon-circle bg.
        val thumbSource = item.thumbnailSource
        column.addView(
            sectionRow(
                title = item.name,
                subtitle = null,
                iconRes = R.drawable.ic_garden,
                thumb = thumbSource?.let { source -> { iv: ImageView -> bindPlantThumb(iv, source) } },
                onClick = {
                    onPick(item.id)
                    dialog.dismiss()
                },
            ),
        )
    }
    dialog = MaterialAlertDialogBuilder(this)
        .setTitle(R.string.add_to_garden)
        .setView(NestedScrollView(this).apply { addView(column) })
        .setPositiveButton(R.string.create_new_plant) { _, _ -> onCreate() }
        .setNegativeButton(R.string.cancel, null)
        .show()
    return dialog
}

private fun AppCompatActivity.bindPlantThumb(imageView: ImageView, source: String) {
    Glide.with(this)
        .load(source)
        .format(DecodeFormat.PREFER_RGB_565)
        .transform(CenterCrop(), RoundedCorners(dpx(17)))
        .placeholder(R.drawable.ic_garden)
        .error(R.drawable.ic_garden)
        .into(imageView)
}
