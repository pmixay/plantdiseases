package com.plantdiseases.app.billing

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RuStorePayConfigurationTest {
    @Test
    fun `blank operator configuration is safely incomplete`() {
        val config = RuStorePayConfiguration("", "", "", enabled = false)
        assertFalse(config.isComplete)
        assertTrue(config.productIds.isEmpty())
    }

    @Test
    fun `one or two configured products are accepted without fallback ids`() {
        val monthly = RuStorePayConfiguration("123", "monthly", "", enabled = true)
        assertTrue(monthly.isComplete)
        assertEquals(listOf("monthly"), monthly.productIds)

        val both = RuStorePayConfiguration("123", "monthly", "yearly", enabled = true)
        assertEquals(listOf("monthly", "yearly"), both.productIds)
    }

    @Test
    fun `plus and pro products map to their tier and period`() {
        val config = RuStorePayConfiguration(
            consoleAppId = "123",
            monthlyProductId = "pro_m",
            yearlyProductId = "pro_y",
            enabled = true,
            plusMonthlyProductId = "plus_m",
            plusYearlyProductId = "plus_y",
        )
        assertEquals(listOf("plus_m", "plus_y", "pro_m", "pro_y"), config.productIds)
        assertEquals("plus_y", config.productId(SubscriptionTier.PLUS, yearly = true))
        assertEquals("pro_m", config.productId(SubscriptionTier.PRO, yearly = false))
        assertEquals("", config.productId(SubscriptionTier.FREE, yearly = true))
        assertEquals(SubscriptionTier.PLUS, config.tierOf("plus_m"))
        assertEquals(SubscriptionTier.PRO, config.tierOf("pro_y"))
        assertEquals(null, config.tierOf("unknown"))
        assertEquals(null, config.tierOf(""))
    }
}
