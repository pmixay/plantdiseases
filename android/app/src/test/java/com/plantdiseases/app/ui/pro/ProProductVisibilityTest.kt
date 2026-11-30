package com.plantdiseases.app.ui.pro

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProProductVisibilityTest {
    private val monthly = "plantdiseases_pro_monthly"
    private val yearly = "plantdiseases_pro_yearly"

    @Test
    fun `a plan is listed while payments are closed, with no catalog to wait for`() {
        assertTrue(
            shouldShowPlanCard(
                hasPlan = false,
                productId = "",
                paymentsOpen = false,
                allowedProductIds = emptySet(),
                catalogResolved = false,
                loadedProductIds = emptySet(),
            ),
        )
    }

    @Test
    fun `a plan the account already holds is never listed`() {
        assertFalse(shouldShowPlanCard(true, monthly, false, emptySet(), false, emptySet()))
        assertFalse(shouldShowPlanCard(true, monthly, true, setOf(monthly), false, emptySet()))
    }

    @Test
    fun `with payments open only allowed products show, while the catalog loads`() {
        assertTrue(shouldShowPlanCard(false, monthly, true, setOf(monthly, yearly), false, emptySet()))
        assertFalse(shouldShowPlanCard(false, monthly, true, emptySet(), false, emptySet()))
    }

    @Test
    fun `with payments open a resolved partial catalog hides a missing sku`() {
        val allowed = setOf(monthly, yearly)
        val loaded = setOf(monthly)

        assertTrue(shouldShowPlanCard(false, monthly, true, allowed, true, loaded))
        assertFalse(shouldShowPlanCard(false, yearly, true, allowed, true, loaded))
    }

    @Test
    fun `with payments open a blank identifier never shows a card`() {
        assertFalse(shouldShowPlanCard(false, "", true, setOf(""), false, emptySet()))
    }
}
