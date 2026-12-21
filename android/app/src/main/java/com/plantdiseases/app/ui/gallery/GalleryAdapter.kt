package com.plantdiseases.app.ui.gallery

import android.content.Context
import android.view.LayoutInflater
import android.view.ViewGroup
import android.widget.ImageView
import androidx.core.view.isInvisible
import androidx.core.view.isVisible
import androidx.recyclerview.widget.DiffUtil
import androidx.recyclerview.widget.ListAdapter
import androidx.recyclerview.widget.RecyclerView
import com.bumptech.glide.Glide
import com.bumptech.glide.load.DecodeFormat
import com.bumptech.glide.load.engine.DiskCacheStrategy
import com.bumptech.glide.load.resource.bitmap.CenterCrop
import com.bumptech.glide.load.resource.bitmap.RoundedCorners
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.plantdiseases.app.R
import com.plantdiseases.app.data.local.LiveScanCard
import com.plantdiseases.app.data.model.ScanHistoryItem
import com.plantdiseases.app.data.repository.LiveScanHistoryItem
import com.plantdiseases.app.databinding.ItemGalleryLiveScanBinding
import com.plantdiseases.app.databinding.ItemGalleryScanBinding
import com.plantdiseases.app.ui.live.leafShare
import com.plantdiseases.app.util.DiseaseLabels
import com.plantdiseases.app.util.ImageUtils
import com.plantdiseases.app.util.LocaleHelper
import java.io.File

/**
 * RecyclerView adapter for the scan-history gallery. A photo scan shows its
 * localised disease name, relative date, status-coloured accent and a Glide
 * thumbnail. A live scan has its own card: the plant, a strip of checked
 * leaves and the combined verdict as a share of leaves. A tap fires [onClick];
 * a long-press confirms before [onDelete].
 */
class GalleryAdapter(
    private val onClick: (GalleryItem) -> Unit,
    private val onDelete: (GalleryItem) -> Unit,
) : ListAdapter<GalleryItem, RecyclerView.ViewHolder>(DIFF_CALLBACK) {

    class PhotoHolder(val binding: ItemGalleryScanBinding) : RecyclerView.ViewHolder(binding.root)

    class LiveHolder(val binding: ItemGalleryLiveScanBinding) : RecyclerView.ViewHolder(binding.root)

    override fun getItemViewType(position: Int) = when (getItem(position)) {
        is GalleryItem.Photo -> TYPE_PHOTO
        is GalleryItem.Live -> TYPE_LIVE
    }

    override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): RecyclerView.ViewHolder {
        val inflater = LayoutInflater.from(parent.context)
        return if (viewType == TYPE_LIVE) {
            LiveHolder(ItemGalleryLiveScanBinding.inflate(inflater, parent, false))
        } else {
            PhotoHolder(ItemGalleryScanBinding.inflate(inflater, parent, false))
        }
    }

    override fun onBindViewHolder(holder: RecyclerView.ViewHolder, position: Int) {
        val item = getItem(position)
        when (item) {
            is GalleryItem.Photo -> bindPhoto((holder as PhotoHolder).binding, item.scan)
            is GalleryItem.Live -> bindLive((holder as LiveHolder).binding, item.scan)
        }
        val root = holder.itemView
        root.setOnClickListener { onClick(item) }
        root.setOnLongClickListener {
            MaterialAlertDialogBuilder(root.context)
                .setTitle(R.string.delete_scan)
                .setMessage(R.string.delete_scan_confirm)
                .setPositiveButton(R.string.delete) { _, _ -> onDelete(item) }
                .setNegativeButton(R.string.cancel, null)
                .show()
            true
        }
    }

    private fun bindPhoto(binding: ItemGalleryScanBinding, item: ScanHistoryItem) {
        val context = binding.root.context
        val displayName = when {
            item.isNotAPlant -> context.getString(R.string.not_a_plant_diagnosis_name)
            LocaleHelper.isRussian(context) -> item.diseaseNameRu
            else -> item.diseaseName
        }
        binding.tvDiseaseName.text = displayName
        // Per-item label so TalkBack distinguishes thumbnails instead of
        // announcing the same generic string on every card.
        binding.ivPlant.contentDescription = displayName
        binding.tvDate.text = ImageUtils.formatRelativeDate(context, item.timestamp)
        // Confidence on a NAP card is misleading — hide the percentage.
        if (item.isNotAPlant) {
            binding.tvConfidence.text = ""
        } else {
            binding.tvConfidence.text =
                context.getString(R.string.confidence_format, (item.confidence * 100).toInt())
        }

        val statusColor = when {
            item.isNotAPlant -> R.color.neutral_blue
            item.isHealthy -> R.color.healthy_green
            else -> R.color.disease_red
        }
        binding.statusIndicator.setBackgroundColor(context.getColor(statusColor))
        binding.tvDiseaseName.setTextColor(context.getColor(statusColor))

        // RoundedCorners takes pixels — density-scale 16dp so the photo
        // corners match the card instead of looking near-square on hidpi.
        val cornerPx = (16 * context.resources.displayMetrics.density).toInt()
        Glide.with(context)
            .load(File(item.imagePath))
            .diskCacheStrategy(DiskCacheStrategy.ALL)
            // RGB_565 halves the per-thumbnail bitmap footprint — at grid
            // thumbnail size the quality loss is imperceptible, but on a
            // long scan list it roughly halves the scrolling RAM peak that
            // OOMs low-end devices. Full-screen photos keep ARGB_8888.
            .format(DecodeFormat.PREFER_RGB_565)
            .transform(CenterCrop(), RoundedCorners(cornerPx))
            .placeholder(R.drawable.ic_plant_placeholder)
            .into(binding.ivPlant)
    }

    private fun bindLive(binding: ItemGalleryLiveScanBinding, item: LiveScanHistoryItem) = with(binding) {
        val context = root.context
        val card = item.card
        val title = verdictTitle(context, card)
        val count = when {
            card.isDiseased -> leafShare(context, card.affected, card.checked)
            card.isHealthy -> leafShare(context, card.healthy, card.checked)
            card.unresolved == 1 -> context.getString(R.string.live_scan_one_unresolved)
            else -> context.getString(R.string.live_scan_unresolved_count, card.unresolved)
        }
        val date = ImageUtils.formatRelativeDate(context, card.timestamp)
        liveTitle.text = title
        liveCount.text = count
        liveDate.text = date
        root.contentDescription = context.getString(R.string.live_scan_card_label, title, count, date)
        val color = context.getColor(
            when {
                card.isDiseased -> R.color.disease_red
                card.isHealthy -> R.color.healthy_green
                else -> R.color.neutral_blue
            },
        )
        liveStatus.setBackgroundColor(color)
        liveTitle.setTextColor(color)

        loadPrivate(livePhoto, item.cover)
        listOf(liveLeaf1, liveLeaf2, liveLeaf3).forEachIndexed { index, view ->
            loadPrivate(view, item.leaves.getOrNull(index))
        }
        // An empty slot keeps its width, so one leaf does not stretch across the card.
        liveLeaf2.isInvisible = item.leaves.size < 2
        liveLeafLast.isInvisible = item.leaves.size < 3
        val hidden = item.leaves.size - 2
        liveMore.isVisible = hidden > 1
        liveMore.text = context.getString(R.string.live_scan_more_leaves, hidden)
    }

    private fun verdictTitle(context: Context, card: LiveScanCard): String {
        val key = card.classKey ?: return context.getString(R.string.status_inconclusive)
        if (card.isHealthy) return context.getString(R.string.status_healthy)
        val russian = LocaleHelper.isRussian(context)
        val name = if (russian) card.diseaseNameRu else card.diseaseName
        return name.ifBlank { DiseaseLabels.displayName(key, russian) ?: key }
    }

    /** Not disk-cached: a deleted live scan must leave no copy of its photos behind. */
    private fun loadPrivate(view: ImageView, file: File?) {
        Glide.with(view.context)
            .load(file)
            .diskCacheStrategy(DiskCacheStrategy.NONE)
            .format(DecodeFormat.PREFER_RGB_565)
            .centerCrop()
            .placeholder(R.drawable.ic_plant_placeholder)
            .error(R.drawable.ic_plant_placeholder)
            .into(view)
    }

    companion object {
        private const val TYPE_PHOTO = 0
        private const val TYPE_LIVE = 1

        private val DIFF_CALLBACK = object : DiffUtil.ItemCallback<GalleryItem>() {
            override fun areItemsTheSame(old: GalleryItem, new: GalleryItem) = when (old) {
                is GalleryItem.Photo -> new is GalleryItem.Photo && old.scan.id == new.scan.id
                is GalleryItem.Live -> new is GalleryItem.Live && old.scan.card.passId == new.scan.card.passId
            }

            override fun areContentsTheSame(old: GalleryItem, new: GalleryItem) = old == new
        }
    }
}
