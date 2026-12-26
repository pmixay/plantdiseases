package com.plantdiseases.app.ui.live

import android.app.Application
import android.provider.OpenableColumns
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.util.live.LiveSessionReport
import java.io.FileNotFoundException
import org.junit.Assert.assertThrows
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveReportProviderTest {
    @Test
    fun onlyTheLatestReadOnlyReportHasMetadata() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val report = LiveSessionReport("test", 500L, 3, 5.0, 0)
        val data = report.toJson().encodeToByteArray()
        val provider = LiveReportProvider()
        val previous = LiveReportProvider.publish(app, data)
        val current = LiveReportProvider.publish(app, data)
        assertThat(provider.getType(previous)).isNull()
        assertThrows(FileNotFoundException::class.java) { provider.openFile(previous, "r") }
        assertThrows(FileNotFoundException::class.java) { provider.openFile(current, "w") }
        assertThat(provider.getType(current)).isEqualTo("application/json")
        val columns = arrayOf(OpenableColumns.SIZE, OpenableColumns.DISPLAY_NAME)
        requireNotNull(provider.query(current, columns, null, null, null)).use { cursor ->
            assertThat(cursor.moveToFirst()).isTrue()
            assertThat(cursor.getLong(0)).isEqualTo(data.size.toLong())
            assertThat(cursor.getString(1)).endsWith(".json")
        }
    }
}
