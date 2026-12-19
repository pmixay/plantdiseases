package com.plantdiseases.app.billing

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProUiTest {
    @Test
    fun `plans are hidden and cannot be bought in this release`() {
        assertFalse(ProUi.ENABLED)
        assertFalse(ProUi.PAYMENTS_OPEN)
    }

    @Test
    fun `a free user is locked out of paid features while plans are offered`() {
        ProFeature.entries.forEach { feature ->
            assertFalse(ProUi.allows(EntitlementState.Free, feature, offered = true))
            assertFalse(ProUi.allows(EntitlementState.Unavailable(), feature, offered = true))
        }
    }

    @Test
    fun `nothing is locked when plans are switched off`() {
        ProFeature.entries.forEach { feature ->
            assertTrue(ProUi.allows(EntitlementState.Free, feature, offered = false))
            assertTrue(ProUi.allows(EntitlementState.Free, feature))
        }
    }
}
