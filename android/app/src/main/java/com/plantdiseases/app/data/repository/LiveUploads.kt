package com.plantdiseases.app.data.repository

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.IdentifyResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import kotlinx.coroutines.flow.Flow

/** What the server says about a pass before its answer is complete. */
sealed interface LiveUpdate {
    /** The pass is taken and paid for. Only now may its wide photo follow. */
    data object Accepted : LiveUpdate

    /** The answer for the frame at [index], in the order sent. A later one replaces it. */
    class Leaf(val index: Int, val result: AnalysisResponse) : LiveUpdate
}

/** The network and account side of one live pass. [LiveScanRepository] in the app. */
interface LiveUploads {
    /** Whether the server can be reached. */
    val online: Flow<Boolean>

    /** The signed-in account's session, or null for a guest. */
    val account: Flow<String?>

    /** False once the account that started a pass is no longer signed in. A guest's pass has no [owner]. */
    fun isCurrent(owner: String?): Boolean

    /**
     * Send the pass's frames once, as the account session [sessionId] or as a guest. The caller
     * repeats the call with the same [passId] after a [LiveRetryException]; any other failure is final.
     */
    suspend fun confirm(
        frames: List<ByteArray>,
        passId: String,
        sessionId: String?,
        onUpdate: suspend (LiveUpdate) -> Unit = {},
    ): Result<LiveConfirmation>

    /** The pass's PlantNet lookup for one metadata-free whole-plant JPEG. One per pass id. */
    suspend fun identifyWholePlant(
        jpeg: ByteArray,
        passId: String,
        locale: String,
        sessionId: String?,
    ): Result<IdentifyResponse>
}
