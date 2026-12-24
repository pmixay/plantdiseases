package com.plantdiseases.app.ui.live

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveScanStringsTest {
    @Test
    fun sensitivityDisclosureStatesAllUnsupportedClaims() {
        val text = ApplicationProvider.getApplicationContext<Application>()
            .getString(R.string.live_scan_map_note)
        assertThat(text).contains("location")
        assertThat(text).contains("size")
        assertThat(text).contains("severity")
    }
}
