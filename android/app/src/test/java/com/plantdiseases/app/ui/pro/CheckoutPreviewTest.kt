package com.plantdiseases.app.ui.pro

import com.plantdiseases.app.billing.ProUi
import com.plantdiseases.app.billing.SubscriptionCatalog
import com.plantdiseases.app.billing.SubscriptionPeriod
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CheckoutPreviewTest {
    @Test
    fun `the preview shows both local prices in both languages without locking existing access`() {
        val russian = Locale.forLanguageTag("ru-RU")
        for (locale in listOf(russian, Locale.US)) {
            val monthly = SubscriptionCatalog.price(SubscriptionPeriod.MONTH, locale)
            val yearly = SubscriptionCatalog.price(SubscriptionPeriod.YEAR, locale)
            assertEquals("399", monthly.filter(Char::isDigit))
            assertEquals("2490", yearly.filter(Char::isDigit))
            assertTrue(monthly.contains("₽") || monthly.contains("RUB"))
            assertTrue(yearly.contains("₽") || yearly.contains("RUB"))
        }
        assertTrue(ProUi.PREVIEW_VISIBLE)
        assertFalse(ProUi.ENABLED)
    }

    @Test
    fun `checkout never opens an untrusted or insecure destination`() {
        val valid = "https://yoomoney.ru/api-pages/v2/payment-confirm/epl"
        assertEquals(valid, checkoutConfirmationUrl(valid))
        listOf(
            null,
            "http://yoomoney.ru/checkout",
            "https://yoomoney.ru.invalid/checkout",
            "https://someone@yoomoney.ru/checkout",
            "https://yoomoney.ru:444/checkout",
            "javascript:alert(1)",
        ).forEach { assertNull(checkoutConfirmationUrl(it)) }
    }

    @Test
    fun `order identifiers cannot be used to build arbitrary account requests`() {
        val valid = "5fe29d42-ebac-4b3f-a84b-6130f01723a4"
        assertEquals(valid, checkoutOrderId(valid))
        assertNull(checkoutOrderId("../entitlements"))
        assertNull(checkoutOrderId("1-1-1-1-1"))
        assertNull(checkoutOrderId(null))
    }
}
