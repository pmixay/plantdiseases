package com.plantdiseases.app.util.live

import com.plantdiseases.app.auth.AuthenticationUnavailableException
import com.plantdiseases.app.data.account.AccountApiException
import com.plantdiseases.app.data.repository.CommunityRequestException
import com.plantdiseases.app.data.repository.InvalidAnalysisResponseException
import com.plantdiseases.app.data.repository.LiveRetryException
import com.plantdiseases.app.data.repository.ProRequiredException
import com.plantdiseases.app.data.repository.QuotaExhaustedException
import java.io.IOException

/** Why a check gave no answers, and so what the person can do next. */
internal enum class LiveProblem {
    /** The pass ended without a leaf photo. */
    NO_PHOTOS,

    /** No attempt got the whole batch off the phone. */
    NOT_SENT,

    /** The server could not take or finish the batch right now. */
    BUSY,

    /** The account's live scans are used up. */
    LIMIT,

    /** The daily limit for one network, which comes without quota details. */
    NETWORK_LIMIT,

    /** The server had this batch and no longer keeps its answers. */
    ALREADY_USED,

    /** The whole batch was sent and the connection was lost before the last answer. */
    NO_ANSWER,

    /** The server refused the batch or gave an answer nobody can use. */
    FAILED,
    ;

    /**
     * The same batch may go out again under the same pass id. The server keeps a batch and its answers
     * by that id, so it charges nothing more and goes on where it was.
     */
    val canResend get() = this == NOT_SENT || this == BUSY || this == NO_ANSWER
}

/**
 * [uploaded] is true once the last byte of the latest attempt was handed to the network, and [earlier]
 * when an attempt before it got that far.
 */
internal fun liveProblem(error: Throwable, uploaded: Boolean, earlier: Boolean = false): LiveProblem = when (error) {
    is QuotaExhaustedException, is ProRequiredException -> LiveProblem.LIMIT
    is LiveRetryException -> LiveProblem.BUSY
    is CommunityRequestException -> when (error.statusCode) {
        409 -> LiveProblem.ALREADY_USED
        429 -> LiveProblem.NETWORK_LIMIT
        else -> LiveProblem.FAILED
    }
    // Photos the server would not take, or an answer of its own that is broken: both stay as they are.
    is IllegalArgumentException, is InvalidAnalysisResponseException -> LiveProblem.FAILED
    else -> when {
        !uploaded -> if (earlier) LiveProblem.NO_ANSWER else LiveProblem.NOT_SENT
        error is IOException -> LiveProblem.NO_ANSWER
        else -> LiveProblem.FAILED
    }
}

/** Another attempt in a few seconds may go through. A refusal, or a missing sign-in, stays as it is. */
internal val Throwable.passesByItself
    get() = this is LiveRetryException ||
        this is IOException ||
        this is AuthenticationUnavailableException ||
        (this is AccountApiException && statusCode >= 500)
