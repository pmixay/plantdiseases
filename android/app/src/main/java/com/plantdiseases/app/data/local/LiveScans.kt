package com.plantdiseases.app.data.local

import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Entity
import androidx.room.ForeignKey
import androidx.room.Index
import androidx.room.Insert
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Transaction

/**
 * One finished live scan. It has its own table because `scans` feeds plant
 * health, the garden, profile stats, community and feedback, which all assume
 * one photo and one diagnosis. The photos are files (see LiveScanStore).
 * Added by MIGRATION_9_10; `uncertain` and `plant_id` by MIGRATION_10_11.
 */
@Entity(
    tableName = "live_scans",
    foreignKeys = [
        ForeignKey(
            entity = PlantEntity::class,
            parentColumns = ["id"],
            childColumns = ["plant_id"],
            onDelete = ForeignKey.SET_NULL,
        ),
    ],
    indices = [
        Index(value = ["pass_id"], unique = true),
        Index(value = ["timestamp"]),
        Index(value = ["plant_id"]),
    ],
)
data class LiveScanEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    /** The pass's operation id. Unique, so a pass is saved at most once. Names the photo directory. */
    @ColumnInfo(name = "pass_id") val passId: String,
    @ColumnInfo(name = "timestamp") val timestamp: Long,
    @ColumnInfo(name = "species_scientific") val speciesScientific: String? = null,
    @ColumnInfo(name = "species_common") val speciesCommon: String? = null,
    /** Class of the combined verdict. NULL when the scan stayed inconclusive. */
    @ColumnInfo(name = "class_key") val classKey: String? = null,
    @ColumnInfo(name = "disease_name") val diseaseName: String = "",
    @ColumnInfo(name = "disease_name_ru") val diseaseNameRu: String = "",
    @ColumnInfo(name = "checked") val checked: Int,
    @ColumnInfo(name = "healthy") val healthy: Int,
    @ColumnInfo(name = "unresolved") val unresolved: Int,
    /** Leaves with the leading disease, zero without one. */
    @ColumnInfo(name = "affected") val affected: Int,
    @ColumnInfo(name = "disease_count") val diseaseCount: Int,
    /** A versioned [com.plantdiseases.app.data.model.LiveScanRecord]. */
    @ColumnInfo(name = "result_json") val resultJson: String,
    /** The verdict rests on weak or ambiguous answers, so no list may show it as a fact. */
    @ColumnInfo(name = "uncertain", defaultValue = "0") val uncertain: Boolean = false,
    /** The garden plant this scan belongs to, if any. */
    @ColumnInfo(name = "plant_id") val plantId: Long? = null,
)

/** The columns a gallery card needs, without the per-leaf JSON. */
data class LiveScanCard(
    @ColumnInfo(name = "pass_id") val passId: String,
    @ColumnInfo(name = "timestamp") val timestamp: Long,
    @ColumnInfo(name = "class_key") val classKey: String?,
    @ColumnInfo(name = "disease_name") val diseaseName: String,
    @ColumnInfo(name = "disease_name_ru") val diseaseNameRu: String,
    @ColumnInfo(name = "checked") val checked: Int,
    @ColumnInfo(name = "healthy") val healthy: Int,
    @ColumnInfo(name = "unresolved") val unresolved: Int,
    @ColumnInfo(name = "affected") val affected: Int,
    @ColumnInfo(name = "disease_count") val diseaseCount: Int,
    @ColumnInfo(name = "uncertain") val uncertain: Boolean = false,
    @ColumnInfo(name = "plant_id") val plantId: Long? = null,
) {
    /** A disease leads the verdict, for certain or not. */
    val hasDisease get() = diseaseCount > 0

    /** Diseased for certain. An [uncertain] verdict is neither this nor [isHealthy]. */
    val isDiseased get() = hasDisease && !uncertain
    val isHealthy get() = classKey != null && !hasDisease && !uncertain
}

private const val CARD_COLUMNS = "pass_id, timestamp, class_key, disease_name, disease_name_ru, checked, healthy, " +
    "unresolved, affected, disease_count, uncertain, plant_id"

@Dao
abstract class LiveScanDao {
    @Query("SELECT $CARD_COLUMNS FROM live_scans ORDER BY timestamp DESC")
    abstract suspend fun getCards(): List<LiveScanCard>

    @Query("SELECT $CARD_COLUMNS FROM live_scans WHERE plant_id = :plantId ORDER BY timestamp DESC")
    abstract suspend fun getCardsForPlant(plantId: Long): List<LiveScanCard>

    @Query("SELECT * FROM live_scans WHERE plant_id = :plantId AND timestamp < :before ORDER BY timestamp DESC LIMIT 1")
    abstract suspend fun getPrevious(plantId: Long, before: Long): LiveScanEntity?

    @Query("SELECT * FROM live_scans WHERE pass_id = :passId")
    abstract suspend fun getByPassId(passId: String): LiveScanEntity?

    @Query("SELECT pass_id FROM live_scans")
    abstract suspend fun getPassIds(): List<String>

    @Insert
    abstract suspend fun insert(scan: LiveScanEntity): Long

    /** The scan attached to its plant, or no row at all. Without that plant the scan is kept on its own. */
    @Transaction
    open suspend fun insertWithPlant(scan: LiveScanEntity) {
        insert(scan.copy(plantId = null))
        scan.plantId?.let { attach(scan.passId, it) }
    }

    /** Changes nothing when the plant was deleted in the meantime. Returns the number of scans attached. */
    @Query(
        "UPDATE live_scans SET plant_id = :plantId " +
            "WHERE pass_id = :passId AND EXISTS (SELECT 1 FROM plants WHERE id = :plantId)",
    )
    abstract suspend fun attach(passId: String, plantId: Long): Int

    /** Changes nothing for a scan that was deleted meanwhile. */
    @Query("UPDATE live_scans SET species_scientific = :scientific, species_common = :common WHERE pass_id = :passId")
    abstract suspend fun setSpecies(passId: String, scientific: String?, common: String?)

    @Query("DELETE FROM live_scans WHERE pass_id = :passId")
    abstract suspend fun deleteByPassId(passId: String)

    @Query("DELETE FROM live_scans")
    abstract suspend fun deleteAll()
}
