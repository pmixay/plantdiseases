package com.plantdiseases.app.ui.live

import android.content.ClipData
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.plantdiseases.app.R
import com.plantdiseases.app.util.live.LiveSessionReport
import java.io.FileNotFoundException
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private const val REPORT_TYPE = "application/json"

/** The readable result as plain text, like a photo scan without its picture. */
internal fun AppCompatActivity.shareLiveText(text: String) {
    val share = Intent(Intent.ACTION_SEND).apply {
        type = "text/plain"
        putExtra(Intent.EXTRA_TEXT, text)
    }
    startActivity(Intent.createChooser(share, getString(R.string.share)))
}

/**
 * The image-free session report, with the readable result as the message when there is one.
 * Its numbers are for the people who tune the scan: offer it only after [seesLiveReport].
 */
internal fun AppCompatActivity.shareLiveReport(result: LiveSessionReport, text: String? = null, stillCurrent: () -> Boolean): Job =
    shareLiveReport({ result.toJson().encodeToByteArray() }, text, stillCurrent)

/** As above, for a report that [read] loads off the main thread, such as a saved scan's file. */
internal fun AppCompatActivity.shareLiveReport(read: () -> ByteArray, text: String?, stillCurrent: () -> Boolean): Job =
    lifecycleScope.launch {
        val bytes = withContext(Dispatchers.IO) { runCatching(read).getOrNull() }
        if (!stillCurrent()) return@launch
        if (bytes == null) {
            Toast.makeText(this@shareLiveReport, R.string.live_scan_share_error, Toast.LENGTH_SHORT).show()
            return@launch
        }
        val uri = LiveReportProvider.publish(this@shareLiveReport, bytes)
        val share = Intent(Intent.ACTION_SEND).apply {
            type = REPORT_TYPE
            putExtra(Intent.EXTRA_STREAM, uri)
            text?.let { putExtra(Intent.EXTRA_TEXT, it) }
            clipData = ClipData.newRawUri(null, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(Intent.createChooser(share, getString(R.string.live_scan_share)))
    }

/** Stream the image-free JSON without a cache file or a potentially oversized Binder extra. */
class LiveReportProvider : ContentProvider() {
    override fun onCreate() = true

    override fun getType(uri: Uri): String? = REPORT_TYPE.takeIf { current?.first == uri }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? {
        val bytes = current?.takeIf { it.first == uri }?.second ?: return null
        val columns = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        val cursor = MatrixCursor(columns)
        val row = cursor.newRow()
        columns.forEach { column ->
            row.add(
                when (column) {
                    OpenableColumns.DISPLAY_NAME -> uri.lastPathSegment
                    OpenableColumns.SIZE -> bytes.size.toLong()
                    else -> null
                },
            )
        }
        return cursor
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val bytes = current?.takeIf { mode == "r" && it.first == uri }?.second
            ?: throw FileNotFoundException("Live report unavailable")
        return openPipeHelper(uri, REPORT_TYPE, null, bytes) { output, _, _, _, _ ->
            try {
                ParcelFileDescriptor.AutoCloseOutputStream(output).use { it.write(bytes) }
            } catch (_: IOException) {
                // A recipient can close its end early.
            }
        }
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) = 0

    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?) = 0

    companion object {
        // Keep only the latest export. Never reuse a grant for another report.
        private const val REPORT_LIFETIME_MS = 86_400_000L

        @Volatile
        private var current: Pair<Uri, ByteArray>? = null

        internal fun publish(context: Context, bytes: ByteArray): Uri {
            val uri = Uri.Builder()
                .scheme("content")
                .authority("${context.packageName}.livereports")
                .appendPath("live-${UUID.randomUUID()}.json")
                .build()
            current = uri to bytes
            Handler(Looper.getMainLooper()).postDelayed({
                if (current?.first == uri) current = null
            }, REPORT_LIFETIME_MS)
            return uri
        }
    }
}
