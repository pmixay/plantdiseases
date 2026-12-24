package com.plantdiseases.app.util.live

import com.plantdiseases.app.auth.AuthenticationUnavailableException
import com.plantdiseases.app.data.repository.CommunityRequestException
import com.plantdiseases.app.data.repository.InvalidAnalysisResponseException
import com.plantdiseases.app.data.repository.RateLimitException
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Test

class LiveProblemTest {
    @Test
    fun aBatchIsSentAgainOnlyWhereTheServerCannotHaveTakenIt() {
        assertEquals(LiveProblem.NOT_SENT, liveProblem(IOException(), uploaded = false))
        assertEquals(LiveProblem.NOT_SENT, liveProblem(AuthenticationUnavailableException(), uploaded = false))
        assertEquals(LiveProblem.NO_ANSWER, liveProblem(IOException(), uploaded = true))
        assertEquals(LiveProblem.FAILED, liveProblem(InvalidAnalysisResponseException("broken"), uploaded = true))
        assertEquals(LiveProblem.FAILED, liveProblem(IllegalArgumentException(), uploaded = false))
        assertEquals(LiveProblem.BUSY, liveProblem(RateLimitException(), uploaded = true))
        val answers = mapOf(
            409 to LiveProblem.ALREADY_USED,
            429 to LiveProblem.NETWORK_LIMIT,
            503 to LiveProblem.BUSY,
            400 to LiveProblem.FAILED,
            500 to LiveProblem.FAILED,
        )
        for ((status, problem) in answers) {
            assertEquals(problem, liveProblem(CommunityRequestException(status), uploaded = true))
        }
        assertEquals(setOf(LiveProblem.NOT_SENT, LiveProblem.BUSY), LiveProblem.entries.filter { it.canResend }.toSet())
    }
}
