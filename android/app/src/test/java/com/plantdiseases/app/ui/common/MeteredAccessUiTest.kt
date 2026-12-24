package com.plantdiseases.app.ui.common

import com.plantdiseases.app.R
import com.plantdiseases.app.data.repository.MeteredFeature
import com.plantdiseases.app.data.repository.ProRequiredException
import com.plantdiseases.app.data.repository.QuotaExhaustedException
import java.time.ZoneId
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MeteredAccessUiTest {
    @Test
    fun `free quota exhaustion keeps authoritative details and offers pro`() {
        val policy = requireNotNull(
            meteredDialogPolicy(
                QuotaExhaustedException(
                    plan = "free",
                    limit = 5,
                    remaining = 0,
                    resetAt = "2026-09-01T00:00:00Z",
                ),
                proOffered = true,
            ),
        )

        assertTrue(policy.offerPro)
        assertEquals(R.string.metered_quota_free_body, policy.message)
        assertEquals(0, policy.remaining)
        assertEquals("2026-09-01T00:00:00Z", policy.resetAt)
    }

    @Test
    fun `plus quota exhaustion offers the step up to pro`() {
        val policy = requireNotNull(
            meteredDialogPolicy(
                QuotaExhaustedException(
                    plan = "plus",
                    limit = 20,
                    remaining = 0,
                    resetAt = "2026-09-01T00:00:00Z",
                ),
                proOffered = true,
            ),
        )

        assertTrue(policy.offerPro)
        assertEquals(R.string.metered_quota_plus_body, policy.message)
    }

    @Test
    fun `pro quota exhaustion never offers another upgrade`() {
        val policy = requireNotNull(
            meteredDialogPolicy(
                QuotaExhaustedException(
                    plan = " PRO ",
                    limit = 30,
                    remaining = 0,
                    resetAt = "2026-09-01T00:00:00Z",
                ),
                proOffered = true,
            ),
        )

        assertFalse(policy.offerPro)
        assertEquals(R.string.metered_quota_pro_body, policy.message)
    }

    @Test
    fun `pro-required response also avoids upgrade when server says pro is active`() {
        val policy = requireNotNull(
            meteredDialogPolicy(
                ProRequiredException(
                    plan = "pro",
                    limit = null,
                    remaining = null,
                    resetAt = null,
                ),
                proOffered = true,
            ),
        )

        assertFalse(policy.offerPro)
        assertEquals(R.string.metered_pro_active_unavailable_title, policy.title)
        assertEquals(R.string.metered_pro_required_active_body, policy.message)
    }

    @Test
    fun `negative remaining values are not rendered`() {
        val policy = requireNotNull(
            meteredDialogPolicy(
                ProRequiredException(
                    plan = "free",
                    limit = 0,
                    remaining = -1,
                    resetAt = " ",
                ),
                proOffered = true,
            ),
        )

        assertTrue(policy.offerPro)
        assertNull(policy.remaining)
        assertNull(policy.resetAt)
    }

    @Test
    fun `quota exhaustion never mentions pro while pro is not offered`() {
        val policy = requireNotNull(
            meteredDialogPolicy(
                QuotaExhaustedException(
                    plan = "free",
                    limit = 1,
                    remaining = 0,
                    resetAt = "2026-09-01T00:00:00Z",
                ),
                proOffered = false,
            ),
        )

        assertFalse(policy.offerPro)
        assertEquals(R.string.metered_quota_title, policy.title)
        assertEquals(R.string.metered_quota_body, policy.message)
        assertEquals("2026-09-01T00:00:00Z", policy.resetAt)
    }

    @Test
    fun `a zero allowance reads as unavailable while pro is not offered`() {
        val policy = requireNotNull(
            meteredDialogPolicy(
                ProRequiredException(
                    plan = "free",
                    limit = 0,
                    remaining = 0,
                    resetAt = null,
                ),
                proOffered = false,
            ),
        )

        assertFalse(policy.offerPro)
        assertEquals(R.string.metered_pro_active_unavailable_title, policy.title)
        assertEquals(R.string.metered_unavailable_body, policy.message)
        // Nothing to wait for: a lock, no reset line, and a way to sign in.
        assertEquals(R.drawable.ic_lock, policy.icon)
        assertNull(policy.resetAt)
        assertTrue(policy.offerSignIn)
    }

    @Test
    fun `quota exhaustion shows a clock and no sign-in offer`() {
        val policy = requireNotNull(
            meteredDialogPolicy(
                QuotaExhaustedException(
                    plan = "free",
                    limit = 10,
                    remaining = 0,
                    resetAt = "2026-09-01T00:00:00Z",
                ),
                proOffered = false,
            ),
        )

        assertEquals(R.drawable.ic_clock, policy.icon)
        assertFalse(policy.offerSignIn)
    }

    @Test
    fun `each feature names the allowance that ran out`() {
        val expected = mapOf(
            MeteredFeature.ANALYSIS to
                Triple(R.string.metered_quota_title_analysis, R.string.metered_quota_body_analysis, R.drawable.ic_scan),
            MeteredFeature.FRONTIER_ANALYSIS to
                Triple(R.string.metered_quota_title_frontier, R.string.metered_quota_body_frontier, R.drawable.ic_sparkle),
            MeteredFeature.IDENTIFICATION to
                Triple(R.string.metered_quota_title_identify, R.string.metered_quota_body_identify, R.drawable.ic_search),
            MeteredFeature.CHAT to
                Triple(R.string.metered_quota_title_chat, R.string.metered_quota_body_chat, R.drawable.ic_doctor_chat),
            MeteredFeature.CARE_PLAN to
                Triple(R.string.metered_quota_title_care_plan, R.string.metered_quota_body_care_plan, R.drawable.ic_care),
            MeteredFeature.LIVE_SCAN to
                Triple(R.string.metered_quota_title_live_scan, R.string.metered_quota_body_live_scan, R.drawable.ic_live_scan),
        )
        expected.forEach { (feature, copy) ->
            val policy = requireNotNull(
                meteredDialogPolicy(
                    QuotaExhaustedException("free", 5, 0, "2026-09-01T00:00:00Z", feature),
                    proOffered = false,
                ),
            )
            assertEquals(feature.name, copy.first, policy.title)
            assertEquals(feature.name, copy.second, policy.message)
            assertEquals(feature.name, copy.third, policy.icon)
        }
    }

    @Test
    fun `a guest who runs out is told signing in gives more`() {
        val policy = requireNotNull(
            meteredDialogPolicy(
                QuotaExhaustedException(
                    plan = "free",
                    limit = 5,
                    remaining = 0,
                    resetAt = "2026-09-01T00:00:00Z",
                    feature = MeteredFeature.CHAT,
                    guest = true,
                ),
                proOffered = false,
            ),
        )

        assertTrue(policy.offerSignIn)
        assertEquals(R.string.metered_quota_guest_hint, policy.hint)
    }

    @Test
    fun `a guest whose live scan was refused can sign in, whatever the server called it`() {
        val refusals = listOf(
            QuotaExhaustedException("guest", 1, 0, "2026-09-01T00:00:00Z", MeteredFeature.LIVE_SCAN, guest = true),
            ProRequiredException("guest", 0, 0, null, MeteredFeature.LIVE_SCAN, guest = true),
        )
        for (refusal in refusals) {
            assertTrue(refusal.refusedAGuest())
            assertTrue(requireNotNull(meteredDialogPolicy(refusal, proOffered = false)).offerSignIn)
        }
        assertFalse(QuotaExhaustedException("free", 1, 0, "", MeteredFeature.LIVE_SCAN).refusedAGuest())
        assertFalse(IllegalStateException().refusedAGuest())
    }

    @Test
    fun `a guest who runs out while plans are offered sees plans and sign-in`() {
        val policy = requireNotNull(
            meteredDialogPolicy(
                QuotaExhaustedException(
                    plan = "free",
                    limit = 5,
                    remaining = 0,
                    resetAt = "2026-09-01T00:00:00Z",
                    guest = true,
                ),
                proOffered = true,
            ),
        )

        assertTrue(policy.offerPro)
        assertTrue(policy.offerSignIn)
        assertEquals(R.string.metered_quota_guest_hint, policy.hint)
    }

    @Test
    fun `a signed-in member who runs out is not asked to sign in`() {
        val policy = requireNotNull(
            meteredDialogPolicy(
                QuotaExhaustedException(
                    plan = "free",
                    limit = 15,
                    remaining = 0,
                    resetAt = "2026-09-01T00:00:00Z",
                ),
                proOffered = true,
            ),
        )

        assertTrue(policy.offerPro)
        assertFalse(policy.offerSignIn)
        assertNull(policy.hint)
    }

    @Test
    fun `while plans are offered the title still names the allowance that ran out`() {
        val policy = requireNotNull(
            meteredDialogPolicy(
                QuotaExhaustedException(
                    plan = "free",
                    limit = 15,
                    remaining = 0,
                    resetAt = "2026-09-01T00:00:00Z",
                    feature = MeteredFeature.CHAT,
                ),
                proOffered = true,
            ),
        )

        assertEquals(R.string.metered_quota_title_chat, policy.title)
        assertEquals(R.drawable.ic_doctor_chat, policy.icon)
        assertEquals(R.string.metered_quota_free_body, policy.message)
    }

    @Test
    fun `reset timestamp is localized in the device zone`() {
        val raw = "2026-09-01T00:30:00Z"
        val zone = ZoneId.of("Europe/Moscow")

        val english = formatMeteredResetAt(raw, Locale.US, zone)
        val russian = formatMeteredResetAt(raw, Locale.forLanguageTag("ru-RU"), zone)

        assertNotNull(english)
        assertNotNull(russian)
        assertTrue(english.orEmpty().contains("2026"))
        assertTrue(russian.orEmpty().contains("2026"))
        assertNotEquals(english, russian)
    }

    @Test
    fun `malformed reset timestamp fails safely`() {
        assertNull(
            formatMeteredResetAt(
                "not-a-server-timestamp",
                Locale.US,
                ZoneId.of("UTC"),
            ),
        )
    }
}
