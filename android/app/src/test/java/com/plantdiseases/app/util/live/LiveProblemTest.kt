package com.plantdiseases.app.util.live

import com.plantdiseases.app.auth.AuthenticationRequiredException
import com.plantdiseases.app.auth.AuthenticationUnavailableException
import com.plantdiseases.app.data.account.AccountApiException
import com.plantdiseases.app.data.repository.CommunityRequestException
import com.plantdiseases.app.data.repository.InvalidAnalysisResponseException
import com.plantdiseases.app.data.repository.LiveRetryException
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveProblemTest {
    @Test
    fun aBatchTheServerMayTakeAgainCanBeSentAgain() {
        assertEquals(LiveProblem.NOT_SENT, liveProblem(IOException(), uploaded = false))
        assertEquals(LiveProblem.NOT_SENT, liveProblem(AuthenticationUnavailableException(), uploaded = false))
        assertEquals(LiveProblem.NO_ANSWER, liveProblem(IOException(), uploaded = true))
        assertEquals(LiveProblem.BUSY, liveProblem(LiveRetryException(), uploaded = true))
        // An earlier attempt got there, so the last one cannot take that back.
        for (last in listOf(IOException(), AuthenticationUnavailableException())) {
            assertEquals(LiveProblem.NO_ANSWER, liveProblem(last, uploaded = false, earlier = true))
        }
        assertEquals(
            setOf(LiveProblem.NOT_SENT, LiveProblem.BUSY, LiveProblem.NO_ANSWER),
            LiveProblem.entries.filter { it.canResend }.toSet(),
        )
    }

    @Test
    fun aRefusalAndABrokenAnswerAreFinal() {
        for (uploaded in listOf(true, false)) {
            assertEquals(LiveProblem.FAILED, liveProblem(InvalidAnalysisResponseException("broken"), uploaded))
            assertEquals(LiveProblem.FAILED, liveProblem(IllegalArgumentException(), uploaded))
        }
        val answers = mapOf(
            409 to LiveProblem.ALREADY_USED,
            429 to LiveProblem.NETWORK_LIMIT,
            400 to LiveProblem.FAILED,
            403 to LiveProblem.FAILED,
            413 to LiveProblem.FAILED,
        )
        for ((status, problem) in answers) {
            assertEquals(problem, liveProblem(CommunityRequestException(status), uploaded = true))
        }
    }

    @Test
    fun onlyWhatCanPassByItselfIsTriedAgainWithoutAsking() {
        val passing = listOf(
            LiveRetryException(3_000L),
            IOException(),
            AuthenticationUnavailableException(),
            AccountApiException(503, "unavailable"),
        )
        assertTrue(passing.all { it.passesByItself })
        val lasting = listOf(
            CommunityRequestException(429),
            CommunityRequestException(409),
            InvalidAnalysisResponseException("broken"),
            IllegalArgumentException(),
            AuthenticationRequiredException(),
            AccountApiException(403, "forbidden"),
        )
        assertFalse(lasting.any { it.passesByItself })
    }
}
