package com.plantdiseases.app.data.repository

import android.app.Application
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.data.local.AppDatabase
import com.plantdiseases.app.data.local.LiveScanCard
import com.plantdiseases.app.data.local.PlantEntity
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.LiveScanRecord
import com.plantdiseases.app.util.live.LiveSpecies
import com.plantdiseases.app.util.live.liveAnswer
import com.plantdiseases.app.util.live.liveScanEntity
import com.plantdiseases.app.util.live.liveScanLeaf
import com.plantdiseases.app.util.live.resultBox
import com.plantdiseases.app.util.live.row
import com.plantdiseases.app.util.live.toResultData
import java.io.File
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveScanStoreTest {
    private lateinit var db: AppDatabase
    private lateinit var root: File
    private lateinit var store: LiveScanStore
    private val passId = UUID.randomUUID().toString()
    private val spots = liveAnswer("leaf_spot", 0.9f).copy(
        diseaseName = "Leaf spot",
        diseaseNameRu = "Пятнистость листьев",
        scanId = "community",
        feedbackReceipt = "receipt",
    )
    private val blurry = AnalysisResponse(
        warnings = listOf("blurry_image"),
        abstained = true,
        abstentionReason = "image_quality",
        verdictStatus = "abstained",
    )
    private val leaves = listOf(
        liveScanLeaf(8, resultBox, spots, true),
        liveScanLeaf(3, resultBox, blurry, false),
        liveScanLeaf(5, resultBox, null, false),
    )
    private val photos = List(3) { index -> { byteArrayOf(index.toByte()) } }

    @Before
    fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java).allowMainThreadQueries().build()
        root = File(context.filesDir, "live_store_test").apply { deleteRecursively() }
        store = LiveScanStore(db.liveScanDao(), root)
    }

    @After
    fun tearDown() {
        db.close()
        root.deleteRecursively()
    }

    private fun entity(id: String = passId, timestamp: Long = 1000L) =
        liveScanEntity(id, leaves, LiveSpecies("Ficus lyrata", "Fiddle-leaf fig"), timestamp)

    @Test
    fun aSavedScanRebuildsTheSameVerdictWithoutItsCapabilities() = runBlocking<Unit> {
        assertThat(store.save(entity(), byteArrayOf(9), photos)).isTrue()
        val saved = requireNotNull(store.find(passId))
        val data = requireNotNull(saved.toResultData(store))
        assertThat(data.rows.map { it.id }).containsExactly(8, 3, 5).inOrder()
        assertThat(data.rows.map { it.reason }).isEqualTo(leaves.map { it.row().reason })
        assertThat(data.combined.main?.diseaseNameRu).isEqualTo("Пятнистость листьев")
        assertThat(data.leaves).isEqualTo(leaves)
        assertThat(data.photos[1]()).isEqualTo(byteArrayOf(1))
        assertThat(saved.resultJson).doesNotContain("\"receipt\"")
        assertThat(data.leaves.first().response?.scanId).isNull()
        val card = store.history().single()
        assertThat(card.cover.readBytes()).isEqualTo(byteArrayOf(9))
        assertThat(card.card.affected).isEqualTo(1)
        assertThat(card.card.unresolved).isEqualTo(2)
        assertThat(card.card.isDiseased).isTrue()
    }

    @Test
    fun theReportIsKeptForSharingAndDeletedWithTheScan() = runBlocking<Unit> {
        assertThat(store.save(entity(), null, photos) { "{}" }).isTrue()
        assertThat(store.reportFile(passId).readText()).isEqualTo("{}")
        store.delete(passId)
        assertThat(store.reportFile(passId).exists()).isFalse()
    }

    @Test
    fun aPassIsSavedOnce() = runBlocking<Unit> {
        store.save(entity(), byteArrayOf(9), photos)
        assertThat(store.save(entity(timestamp = 2000L), byteArrayOf(4), photos)).isTrue()
        val only = store.history().single()
        assertThat(only.card.timestamp).isEqualTo(1000L)
        assertThat(only.cover.readBytes()).isEqualTo(byteArrayOf(9))
    }

    @Test
    fun aFailedPhotoOrAForeignIdLeavesNothingBehind() = runBlocking<Unit> {
        val broken = photos.take(2) + { error("no photo") }
        assertThat(store.save(entity(), byteArrayOf(9), broken)).isFalse()
        assertThat(store.save(entity("../escape"), null, photos)).isFalse()
        assertThat(store.history()).isEmpty()
        assertThat(root.listFiles().orEmpty()).isEmpty()
    }

    @Test
    fun deletingClearingAndTheStartupSweepRemovePhotosToo() = runBlocking<Unit> {
        val other = UUID.randomUUID().toString()
        store.save(entity(), null, photos)
        store.save(entity(other, 2000L), null, photos)
        assertThat(store.history().map { it.card.passId }).containsExactly(other, passId).inOrder()
        assertThat(store.history().last().cover).isEqualTo(store.leafPhoto(passId, 0))
        store.delete(passId)
        assertThat(store.find(passId)).isNull()
        assertThat(File(root, passId).exists()).isFalse()
        val orphan = File(root, UUID.randomUUID().toString()).apply { mkdirs() }
        store.purgeOrphans()
        assertThat(orphan.exists()).isFalse()
        assertThat(store.leafPhoto(other, 0).isFile).isTrue()
        store.clearAll()
        assertThat(store.history()).isEmpty()
        assertThat(root.exists()).isFalse()
    }

    @Test
    fun aLeafRemembersItsPartOfThePlantAndOlderRecordsHaveNone() = runBlocking<Unit> {
        val placed = leaves.mapIndexed { index, leaf -> leaf.copy(band = index.takeIf { it > 0 }) }
        assertThat(store.save(liveScanEntity(passId, placed, null, 1000L), null, photos)).isTrue()
        val data = requireNotNull(store.find(passId)?.toResultData(store))
        assertThat(data.leaves).isEqualTo(placed)
        assertThat(data.rows.map { it.band }).containsExactly(null, 1, 2).inOrder()

        val json = """{"version":1,"leaves":[{"id":4,"left":0.1,"top":0.1,"right":0.9,"bottom":0.9,"confirmed":false}]}"""
        assertThat(requireNotNull(LiveScanRecord.fromJson(json)).leaves.single().band).isNull()
    }

    @Test
    fun anUncertainVerdictIsNeverStoredAsAFact() = runBlocking<Unit> {
        suspend fun card(vararg answers: AnalysisResponse): LiveScanCard {
            val id = UUID.randomUUID().toString()
            val weak = answers.mapIndexed { index, answer -> liveScanLeaf(index, resultBox, answer, false) }
            store.save(liveScanEntity(id, weak, null, 1000L), null, answers.map { { byteArrayOf(1) } })
            return store.history().single { it.card.passId == id }.card
        }

        val disease = card(liveAnswer("pests", 0.6f))
        assertThat(disease.uncertain).isTrue()
        assertThat(disease.hasDisease).isTrue()
        assertThat(disease.isDiseased).isFalse()
        val doubt = listOf("uncertain_healthy")
        val healthy = card(liveAnswer("healthy").copy(warnings = doubt), liveAnswer("healthy").copy(warnings = doubt))
        assertThat(healthy.classKey).isEqualTo("healthy")
        assertThat(healthy.uncertain).isTrue()
        assertThat(healthy.isHealthy).isFalse()
        store.save(entity(), null, photos)
        assertThat(store.history().single { it.card.passId == passId }.card.uncertain).isFalse()
    }

    @Test
    fun aPlantKeepsItsLiveScansUntilItIsDeleted() = runBlocking<Unit> {
        val plant = db.plantDao().insert(PlantEntity(name = "Ficus"))
        val other = db.plantDao().insert(PlantEntity(name = "Monstera"))
        val ids = List(3) { UUID.randomUUID().toString() }
        store.save(liveScanEntity(ids[0], leaves, null, 1000L, plantId = plant), null, photos)
        store.save(entity(ids[1], 2000L), null, photos)
        store.save(entity(ids[2], 3000L), null, photos)
        assertThat(store.attach(ids[1], plant)).isTrue()
        assertThat(store.attach(ids[2], other)).isTrue()
        assertThat(store.attach(UUID.randomUUID().toString(), plant)).isFalse()
        assertThat(store.forPlant(plant).map { it.card.passId }).containsExactly(ids[1], ids[0]).inOrder()
        assertThat(store.forPlant(plant).map { it.card.plantId }.distinct()).containsExactly(plant)
        assertThat(store.previousFor(plant, 2000L)?.passId).isEqualTo(ids[0])
        assertThat(store.previousFor(plant, 1000L)).isNull()

        db.plantDao().deleteById(plant)
        assertThat(store.forPlant(plant)).isEmpty()
        assertThat(store.history()).hasSize(3)
        assertThat(store.find(ids[0])?.plantId).isNull()
        assertThat(store.attach(ids[2], plant)).isFalse()
        assertThat(store.find(ids[2])?.plantId).isEqualTo(other)
    }

    @Test
    fun aScanOfAPlantDeletedMeanwhileIsStillSaved() = runBlocking<Unit> {
        assertThat(store.save(liveScanEntity(passId, leaves, null, 1000L, plantId = 77L), null, photos)).isTrue()
        assertThat(store.find(passId)?.plantId).isNull()
    }

    @Test
    fun aScanThatCannotBeAttachedIsNotHalfSaved() = runBlocking<Unit> {
        val plant = db.plantDao().insert(PlantEntity(name = "Ficus"))
        val scan = liveScanEntity(passId, leaves, null, 1000L, plantId = plant)
        val sql = db.openHelper.writableDatabase
        sql.execSQL("CREATE TRIGGER disk_full BEFORE UPDATE ON live_scans BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        assertThat(store.save(scan, null, photos)).isFalse()
        assertThat(store.find(passId)).isNull()
        assertThat(File(root, passId).exists()).isFalse()

        sql.execSQL("DROP TRIGGER disk_full")
        assertThat(store.save(scan, null, photos)).isTrue()
        assertThat(store.forPlant(plant).single().leaves.first().isFile).isTrue()
    }

    @Test
    fun damagedOrNewerRecordsAreRefused() {
        val json = LiveScanRecord(leaves = leaves).toJson()
        assertThat(LiveScanRecord.fromJson(json)?.leaves).isEqualTo(leaves)
        assertThat(LiveScanRecord.fromJson(LiveScanRecord(version = 2, leaves = leaves).toJson())).isNull()
        assertThat(LiveScanRecord.fromJson("{")).isNull()
        assertThat(entity().copy(resultJson = "{").toResultData(store)).isNull()
    }
}
