package com.plantdiseases.app.util.live

import android.content.Context
import android.util.Log
import com.plantdiseases.app.util.AppJson
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.UUID

/**
 * Immutable, fail-closed storage for the optional live detector bundle.
 *
 * A detector graph is useful only with the sidecar that declares its input
 * size, normalisation and output semantics. Both are published in one slot,
 * and a single SharedPreferences pointer selects the active slot. A partial
 * download therefore cannot become visible to inference.
 */
object LiveModelManager {
    private const val TAG = "LiveModelManager"
    private const val DIR = "live"
    private const val BUNDLES_DIR = "bundles"
    private const val MODEL_PREFIX = "detector_"
    private const val CLASSES_FILE = "classes.json"
    private const val PREFS = "plantdiseases_live"
    private const val MAX_MODEL_BYTES = 64L * 1024L * 1024L

    /** Left free beside a new graph, so that a download never takes the phone's last space. */
    private const val SPARE_BYTES = 32L * 1024L * 1024L
    private const val STAGING_SUFFIX = ".tmp"
    private val SHA_RE = Regex("^[0-9a-f]{64}$")
    private val SLOT_RE = Regex("^[0-9a-f]{64}-[0-9a-f-]{36}$")

    @ConsistentCopyVisibility
    data class InstalledBundle internal constructor(
        val inputSize: Int,
        val modelFile: File,
        val classesFile: File,
        val modelSha256: String,
        val classesSha256: String,
        val bundleSha256: String,
        val version: String,
    )

    private fun root(context: Context): File = File(context.filesDir, DIR)
    private fun bundles(context: Context): File = File(root(context), BUNDLES_DIR)
    private fun modelName(inputSize: Int): String {
        require(inputSize == 320 || inputSize == 640) { "Live detector size must be 320 or 640" }
        return "$MODEL_PREFIX$inputSize.tflite"
    }

    private fun prefs(context: Context) = context.applicationContext
        .getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun key(size: Int, suffix: String) = "${size}_$suffix"

    private fun validDigest(value: String): Boolean = SHA_RE.matches(value.lowercase())

    fun modelFile(context: Context, inputSize: Int): File =
        activeBundle(context, inputSize)?.modelFile
            ?: File(File(root(context), "_inactive"), modelName(inputSize))

    fun classesFile(context: Context, inputSize: Int): File =
        activeBundle(context, inputSize)?.classesFile
            ?: File(File(root(context), "_inactive"), CLASSES_FILE)

    fun isInstalled(context: Context, inputSize: Int): Boolean =
        inspect(context, inputSize, verifyHash = false) != null

    fun verifiedBundle(context: Context, inputSize: Int): InstalledBundle? =
        inspect(context, inputSize, verifyHash = true)

    private fun activeBundle(context: Context, inputSize: Int): InstalledBundle? {
        val all = prefs(context).all
        val modelSha = (all[key(inputSize, "model_sha")] as? String)?.lowercase() ?: return null
        val classesSha = (all[key(inputSize, "classes_sha")] as? String)?.lowercase() ?: return null
        val bundleSha = (all[key(inputSize, "bundle_sha")] as? String)?.lowercase() ?: return null
        val version = all[key(inputSize, "version")] as? String ?: return null
        val slot = all[key(inputSize, "slot")] as? String ?: return null
        if (!listOf(modelSha, classesSha, bundleSha).all(::validDigest) ||
            !SLOT_RE.matches(slot) ||
            !slot.startsWith("$bundleSha-")
        ) {
            return null
        }
        val dir = File(bundles(context), slot)
        return InstalledBundle(
            inputSize,
            File(dir, modelName(inputSize)),
            File(dir, CLASSES_FILE),
            modelSha,
            classesSha,
            bundleSha,
            version,
        )
    }

    private fun inspect(context: Context, inputSize: Int, verifyHash: Boolean): InstalledBundle? {
        val bundle = runCatching { activeBundle(context, inputSize) }.getOrNull() ?: return null
        return runCatching {
            require(bundle.modelFile.isFile && bundle.modelFile.length() in 1..MAX_MODEL_BYTES)
            require(bundle.classesFile.isFile)
            val sidecar = AppJson.parseToJsonElement(bundle.classesFile.readText()).jsonObject
            require(bindingsMatch(sidecar, bundle))
            require(validSidecar(sidecar, inputSize, bundle.version, bundle.modelSha256))
            val semantic = JsonObject(sidecar.filterKeys { it !in RESERVED_BINDINGS })
            require(classesSha256(semantic).equals(bundle.classesSha256, ignoreCase = true))
            require(bundleSha256(bundle.modelSha256, bundle.classesSha256) == bundle.bundleSha256)
            if (verifyHash) require(sha256(bundle.modelFile) == bundle.modelSha256)
            bundle
        }.getOrNull()
    }

    /**
     * Whether [bytes] more fit on the phone. First drops what an install left behind when the
     * process died in the middle of it. The lock keeps a running install's own files safe.
     */
    @Synchronized
    fun makeRoom(context: Context, bytes: Long): Boolean {
        dropLeftovers(bundles(context))
        return context.filesDir.usableSpace >= bytes + SPARE_BYTES
    }

    internal fun dropLeftovers(base: File) {
        base.listFiles().orEmpty()
            .filter { it.name.startsWith(".") && it.name.endsWith(STAGING_SUFFIX) }
            .forEach { it.deleteRecursively() }
    }

    /** Install one size-specific model after validating bytes and sidecar. */
    @Synchronized
    fun install(
        context: Context,
        inputSize: Int,
        body: InputStream,
        expectedModelSha: String,
        expectedClassesSha: String,
        expectedBundleSha: String,
        version: String,
        classes: JsonObject,
    ): Boolean {
        modelName(inputSize)
        val modelSha = expectedModelSha.lowercase()
        val classesSha = expectedClassesSha.lowercase()
        val bundleSha = expectedBundleSha.lowercase()
        val semantic = JsonObject(classes.filterKeys { it !in RESERVED_BINDINGS })
        if (hasReservedBindings(classes) ||
            !listOf(modelSha, classesSha, bundleSha).all(::validDigest) ||
            !validSidecar(semantic, inputSize, version, modelSha) ||
            classesSha256(semantic) != classesSha ||
            bundleSha256(modelSha, classesSha) != bundleSha
        ) {
            body.close()
            return false
        }
        val slot = "$bundleSha-${UUID.randomUUID()}"
        var staging: File? = null
        var published: File? = null
        var activated = false
        return try {
            val base = bundles(context).apply { if (!exists() && !mkdirs()) throw IOException("Cannot create live model directory") }
            val stagingDir = File(base, ".$slot$STAGING_SUFFIX")
            val publishedDir = File(base, slot)
            staging = stagingDir
            published = publishedDir
            require(stagingDir.mkdir()) { "Cannot create live model staging directory" }
            val model = File(stagingDir, modelName(inputSize))
            val actualSha = streamToFile(body, model)
            require(actualSha == modelSha) { "Live detector hash mismatch" }
            val bound = JsonObject(
                semantic + mapOf(
                    "_model_sha256" to JsonPrimitive(actualSha),
                    "_classes_sha256" to JsonPrimitive(classesSha),
                    "_bundle_sha256" to JsonPrimitive(bundleSha),
                    "_model_version" to JsonPrimitive(version),
                ),
            )
            File(stagingDir, CLASSES_FILE).writeText(bound.toString())
            publish(stagingDir, publishedDir)
            val committed = prefs(context).edit()
                .putString(key(inputSize, "model_sha"), modelSha)
                .putString(key(inputSize, "classes_sha"), classesSha)
                .putString(key(inputSize, "bundle_sha"), bundleSha)
                .putString(key(inputSize, "version"), version)
                .putString(key(inputSize, "slot"), slot)
                .commit()
            require(committed) { "Could not commit live model pointer" }
            activated = true
            runCatching { pruneInactive(base, inputSize, slot) }
                .onFailure { Log.w(TAG, "Cannot remove old live detector slots", it) }
            true
        } catch (error: Exception) {
            Log.w(TAG, "Live detector install failed", error)
            false
        } finally {
            body.runCatching { close() }
            if (!activated) published?.deleteRecursively()
            staging?.deleteRecursively()
        }
    }

    private fun streamToFile(body: InputStream, destination: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        var total = 0L
        destination.outputStream().use { output ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = body.read(buffer)
                if (count < 0) break
                if (count == 0) continue
                total += count
                require(total <= MAX_MODEL_BYTES) { "Live detector exceeds size limit" }
                digest.update(buffer, 0, count)
                output.write(buffer, 0, count)
            }
        }
        require(total > 0) { "Live detector download is empty" }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun publish(staging: File, destination: File) {
        try {
            Files.move(staging.toPath(), destination.toPath(), StandardCopyOption.ATOMIC_MOVE)
        } catch (_: AtomicMoveNotSupportedException) {
            Files.move(staging.toPath(), destination.toPath())
        }
    }

    /** Keep one previous generation of each size for readers holding an older pointer. */
    internal fun pruneInactive(base: File, inputSize: Int, active: String) {
        val graph = modelName(inputSize)
        base.listFiles().orEmpty()
            .filter { it.name != active && SLOT_RE.matches(it.name) && File(it, graph).isFile }
            .sortedByDescending { it.lastModified() }
            .drop(1)
            .forEach { it.deleteRecursively() }
    }

    private fun validSidecar(classes: JsonObject, inputSize: Int, version: String, graph: String): Boolean = runCatching {
        val names = classes["class_names"]?.jsonArray?.map { it.jsonPrimitive.content }
            ?: return false
        require(names.isNotEmpty() && names.distinct().size == names.size && names.all { it.isNotBlank() })
        require(classes["model_family"]?.jsonPrimitive?.content == "live_detector")
        require(classes["model_version"]?.jsonPrimitive?.content == version)
        val digests = classes["graph_sha256"]?.jsonObject ?: return false
        require(digests.keys == setOf("320", "640") && digests[inputSize.toString()]?.jsonPrimitive?.content?.lowercase() == graph)
        val training = classes["training"]?.jsonObject ?: return false
        require(training["img_size"]?.jsonPrimitive?.content?.toIntOrNull() == inputSize)
        val inference = classes["inference"]?.jsonObject ?: return false
        require(inference["layout"]?.jsonPrimitive?.content == "NHWC")
        require(inference["output_semantics"]?.jsonPrimitive?.content == "boxes_cxcywh_score_pixels")
        listOf("normalize_mean", "normalize_std").all { key ->
            val values = inference[key]?.jsonArray ?: return false
            values.size == 3 &&
                values.all {
                    val value = it.jsonPrimitive.content.toFloat()
                    value.isFinite() && (key != "normalize_std" || value > 0f)
                }
        }
    }.getOrDefault(false)

    internal fun bindingsMatch(sidecar: JsonObject, bundle: InstalledBundle): Boolean = runCatching {
        sidecar["_model_sha256"]?.jsonPrimitive?.content?.lowercase() == bundle.modelSha256 &&
            sidecar["_classes_sha256"]?.jsonPrimitive?.content?.lowercase() == bundle.classesSha256 &&
            sidecar["_bundle_sha256"]?.jsonPrimitive?.content?.lowercase() == bundle.bundleSha256 &&
            sidecar["_model_version"]?.jsonPrimitive?.content == bundle.version
    }.getOrDefault(false)

    internal fun hasReservedBindings(classes: JsonObject): Boolean =
        RESERVED_BINDINGS.any(classes::containsKey)

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { stream ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = stream.read(buffer)
                if (count < 0) break
                if (count > 0) digest.update(buffer, 0, count)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun canonical(element: JsonElement): String = when (element) {
        JsonNull -> "null"
        is JsonArray -> element.joinToString(",", "[", "]", transform = ::canonical)
        is JsonObject -> element.entries.sortedBy { it.key }
            .joinToString(",", "{", "}") { (key, value) -> "${JsonPrimitive(key)}:${canonical(value)}" }
        is JsonPrimitive -> element.toString()
    }

    private fun classesSha256(classes: JsonObject): String = digest(canonical(classes).toByteArray())

    private fun bundleSha256(modelSha: String, classesSha: String): String {
        val digest = MessageDigest.getInstance("SHA-256")
        digest.update("plantvision-live-detector-v1\u0000".toByteArray())
        digest.update(hexBytes(modelSha))
        digest.update(hexBytes(classesSha))
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun digest(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes)
        .joinToString("") { "%02x".format(it) }

    private fun hexBytes(value: String): ByteArray = ByteArray(value.length / 2) { index ->
        value.substring(index * 2, index * 2 + 2).toInt(16).toByte()
    }

    private val RESERVED_BINDINGS = setOf("_model_sha256", "_classes_sha256", "_bundle_sha256", "_model_version")
}
