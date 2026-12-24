package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.repository.CommunityRequestException
import com.plantdiseases.app.data.repository.ProRequiredException
import com.plantdiseases.app.data.repository.QuotaExhaustedException
import com.plantdiseases.app.data.repository.RateLimitException
import java.io.IOException

/** Why a check gave no answers, and so what the person can do next. */
internal enum class LiveProblem {
    /** The pass ended without a leaf photo. */
    NO_PHOTOS,

    /** The batch did not leave the phone completely. The server drops such a batch before it charges. */
    NOT_SENT,

    /** The server turned the batch away before it charged anything. */
    BUSY,

    /** The account's live scans are used up. */
    LIMIT,

    /** The daily limit for one network, which comes without quota details. */
    NETWORK_LIMIT,

    /** This pass id has had its one batch. */
    ALREADY_USED,

    /** The whole batch was sent and no answer came back. It may have been charged. */
    NO_ANSWER,

    /** The server failed on the batch or refused it. It may have been charged. */
    FAILED,
    ;

    /**
     * The same batch may go out again under the same pass id. The server gives a pass id one batch,
     * so this is true only where it cannot have taken the first one.
     */
    val canResend get() = this == NOT_SENT || this == BUSY
}

/** [uploaded] is true once the last byte of the latest attempt was handed to the network. */
internal fun liveProblem(error: Throwable, uploaded: Boolean): LiveProblem = when (error) {
    is QuotaExhaustedException, is ProRequiredException -> LiveProblem.LIMIT
    is RateLimitException -> LiveProblem.BUSY
    is CommunityRequestException -> when (error.statusCode) {
        409 -> LiveProblem.ALREADY_USED
        429 -> LiveProblem.NETWORK_LIMIT
        503 -> LiveProblem.BUSY
        else -> LiveProblem.FAILED
    }
    // Not photos the server would take, so sending them again cannot help.
    is IllegalArgumentException -> LiveProblem.FAILED
    else -> when {
        !uploaded -> LiveProblem.NOT_SENT
        error is IOException -> LiveProblem.NO_ANSWER
        else -> LiveProblem.FAILED
    }
}
