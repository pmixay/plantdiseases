package com.plantdiseases.app.ui.camera

import com.google.common.truth.Truth.assertThat
import org.junit.Test

class CapabilityRefreshTest {
    private var now = 1_000L
    private val refresh = CapabilityRefresh { now }

    @Test
    fun aReturnToTheTabAsksOnlyWhenTheLastAnswerIsFiveMinutesOld() {
        // The page asks once when it is created.
        assertThat(refresh.isDue(online = true, asking = true)).isFalse()
        refresh.answered()
        now += 299_999
        assertThat(refresh.isDue(online = true, asking = false)).isFalse()
        now++
        assertThat(refresh.isDue(online = true, asking = true)).isFalse()
        assertThat(refresh.isDue(online = true, asking = false)).isTrue()
        refresh.answered()
        assertThat(refresh.isDue(online = true, asking = false)).isFalse()
    }

    @Test
    fun aRequestWithoutAnAnswerIsRepeatedOnTheNextReturn() {
        assertThat(refresh.isDue(online = true, asking = false)).isTrue()
        assertThat(refresh.isDue(online = true, asking = false)).isTrue()
    }

    @Test
    fun theNetworkThatComesBackAsksAtOnceAndAMissingOneNever() {
        refresh.answered()
        assertThat(refresh.isDue(online = false, asking = false)).isFalse()
        now += 600_000
        assertThat(refresh.isDue(online = false, asking = false)).isFalse()
        refresh.answered()
        // A request that was sent into the lost network does not hold it back.
        assertThat(refresh.isDue(online = true, asking = true)).isTrue()
        assertThat(refresh.isDue(online = true, asking = false)).isFalse()
    }
}
