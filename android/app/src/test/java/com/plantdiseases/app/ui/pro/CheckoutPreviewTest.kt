package com.plantdiseases.app.ui.pro

import com.plantdiseases.app.billing.ProUi
import com.plantdiseases.app.billing.SubscriptionCatalog
import com.plantdiseases.app.billing.SubscriptionPeriod
import com.plantdiseases.app.billing.SubscriptionTier
import com.plantdiseases.app.data.account.YooKassaCheckout
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CheckoutPreviewTest {
    @Test
    fun `restored order uses its original request id and server amount`() {
        val order = YooKassaCheckout(
            orderId = "5fe29d42-ebac-4b3f-a84b-6130f01723a4",
            status = "pending",
            requestId = "28dd1ca8-0ac1-4e42-8749-069f46a2a409",
            plan = "plus",
            period = "month",
            amountMinor = 21957,
            currency = "RUB",
        )
        val attempt = requireNotNull(CheckoutAttempt.fromOrder("new-session", order))
        assertEquals("new-session", attempt.sessionId)
        assertEquals(order.requestId, attempt.requestId)
        assertEquals(order.orderId, attempt.orderId)
        val amount = requireNotNull(order.confirmationAmount(attempt))
        assertEquals(21957, amount)
        assertEquals("21957", SubscriptionCatalog.formatRubles(amount, Locale.forLanguageTag("ru")).filter(Char::isDigit))
        assertNull(order.copy(amountMinor = null).confirmationAmount(attempt))
        assertNull(order.copy(currency = "USD").confirmationAmount(attempt))
        assertNull(order.copy(period = "year").confirmationAmount(attempt))
        assertNull(CheckoutAttempt.fromOrder("new-session", order.copy(requestId = null)))
    }

    @Test
    fun `all four provisional prices work offline in both languages`() {
        val offers = listOf(
            Triple(SubscriptionTier.PLUS, SubscriptionPeriod.MONTH, "199"),
            Triple(SubscriptionTier.PLUS, SubscriptionPeriod.YEAR, "1290"),
            Triple(SubscriptionTier.PRO, SubscriptionPeriod.MONTH, "399"),
            Triple(SubscriptionTier.PRO, SubscriptionPeriod.YEAR, "2490"),
        )
        for (locale in listOf(Locale.forLanguageTag("ru-RU"), Locale.US)) {
            for ((tier, period, digits) in offers) {
                val price = SubscriptionCatalog.price(tier, period, locale)
                assertEquals(digits, price.filter(Char::isDigit))
                assertTrue(price.contains("₽") || price.contains("RUB"))
            }
        }
        assertTrue(ProUi.ENABLED)
        assertFalse(ProUi.PAYMENTS_OPEN)
    }

    @Test
    fun `cards show only upgrades independently of store configuration`() {
        val paid = listOf(SubscriptionTier.PLUS, SubscriptionTier.PRO)
        val visible = SubscriptionTier.entries.map { tier -> paid.filter { shouldShowPlanCard(tier, it) } }
        assertEquals(listOf(paid, listOf(SubscriptionTier.PRO), emptyList()), visible)
    }

    @Test
    fun `checkout rejects untrusted URLs and noncanonical order identifiers`() {
        val valid = "https://yoomoney.ru/api-pages/v2/payment-confirm/epl"
        assertEquals(valid, checkoutConfirmationUrl(valid))
        listOf(
            null,
            "http://yoomoney.ru/checkout",
            "https://yoomoney.ru.invalid/checkout",
            "https://someone@yoomoney.ru/checkout",
            "https://yoomoney.ru:444/checkout",
        ).forEach { assertNull(checkoutConfirmationUrl(it)) }
        val id = "5fe29d42-ebac-4b3f-a84b-6130f01723a4"
        assertEquals(id, checkoutOrderId(id))
        assertNull(checkoutOrderId("../entitlements"))
        assertNull(checkoutOrderId("1-1-1-1-1"))
    }
}
