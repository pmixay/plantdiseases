package com.plantdiseases.app.data.local

import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Entity
import androidx.room.Index
import androidx.room.Insert
import androidx.room.PrimaryKey
import androidx.room.Query

/**
 * One finished live scan. It has its own table because `scans` feeds plant
 * health, the garden, profile stats, community and feedback, which all assume
 * one photo and one diagnosis. The photos are files (see LiveScanStore).
 * Added by MIGRATION_9_10.
 */
@Entity(
    tableName = "live_scans",
    indices = [
        Index(value = ["pass_id"], unique = true),
        Index(value = ["timestamp"]),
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
) {
    val isDiseased get() = diseaseCount > 0
    val isHealthy get() = classKey != null && !isDiseased
}

@Dao
interface LiveScanDao {
    @Query(
        "SELECT pass_id, timestamp, class_key, disease_name, disease_name_ru, checked, healthy, " +
            "unresolved, affected, disease_count FROM live_scans ORDER BY timestamp DESC",
    )
    suspend fun getCards(): List<LiveScanCard>

    @Query("SELECT * FROM live_scans WHERE pass_id = :passId")
    suspend fun getByPassId(passId: String): LiveScanEntity?

    @Query("SELECT pass_id FROM live_scans")
    suspend fun getPassIds(): List<String>

    @Insert
    suspend fun insert(scan: LiveScanEntity): Long

    /** Changes nothing for a scan that was deleted meanwhile. */
    @Query("UPDATE live_scans SET species_scientific = :scientific, species_common = :common WHERE pass_id = :passId")
    suspend fun setSpecies(passId: String, scientific: String?, common: String?)

    @Query("DELETE FROM live_scans WHERE pass_id = :passId")
    suspend fun deleteByPassId(passId: String)

    @Query("DELETE FROM live_scans")
    suspend fun deleteAll()
}
