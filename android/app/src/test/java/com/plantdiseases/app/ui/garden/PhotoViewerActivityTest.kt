package com.plantdiseases.app.ui.garden

import android.content.Intent
import androidx.recyclerview.widget.RecyclerView
import androidx.viewpager2.widget.ViewPager2
import com.bumptech.glide.load.engine.DiskCacheStrategy
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class PhotoViewerActivityTest {
    /** A live scan opens up to nine photos, and the neighbours of the first one bind at once. */
    @Test
    fun everyPageOfASeveralPhotoViewerIsItsOwn() {
        val photos = ArrayList(List(9) { "/missing/leaf_$it.jpg" })
        val intent = Intent()
            .putStringArrayListExtra(PhotoViewerActivity.EXTRA_URIS, photos)
            .putExtra(PhotoViewerActivity.EXTRA_START_INDEX, 4)
        val activity = Robolectric.buildActivity(PhotoViewerActivity::class.java, intent).setup().get()
        val pager = activity.findViewById<ViewPager2>(R.id.photo_pager)
        val pages = pager.getChildAt(0) as RecyclerView
        val children = List(pages.childCount) { pages.getChildAt(it) }

        assertThat(activity.isFinishing).isFalse()
        assertThat(children.size).isAtLeast(2)
        assertThat(children.map { System.identityHashCode(it.layoutParams) }).containsNoDuplicates()
        assertThat(children.map { pages.getChildAdapterPosition(it) }).containsNoDuplicates()
        pager.setCurrentItem(8, false)
        assertThat(pager.currentItem).isEqualTo(8)
    }

    /** Glide would otherwise keep a copy of a photo after its scan is deleted. */
    @Test
    fun aPhotoFromThisPhoneIsNeverCopiedToTheDiskCache() {
        for (own in listOf("/data/user/0/app/files/live_scans/pass/leaf_0.jpg", "content://media/photo/1")) {
            assertThat(PhotoViewerActivity.diskCache(own)).isEqualTo(DiskCacheStrategy.NONE)
        }
        assertThat(PhotoViewerActivity.diskCache("https://example.org/a.jpg")).isEqualTo(DiskCacheStrategy.AUTOMATIC)
    }
}
