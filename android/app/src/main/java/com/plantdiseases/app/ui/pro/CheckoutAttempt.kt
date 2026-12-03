package com.plantdiseases.app.ui.pro

import android.os.Bundle
import com.plantdiseases.app.billing.SubscriptionPeriod
import com.plantdiseases.app.billing.SubscriptionTier
import java.net.URI
import java.util.UUID

internal data class CheckoutAttempt(
    val sessionId: String,
    val tier: SubscriptionTier,
    val period: SubscriptionPeriod,
    val requestId: String = UUID.randomUUID().toString(),
    val orderId: String? = null,
) {
    fun save(bundle: Bundle) {
        bundle.putString("checkout_session", sessionId)
        bundle.putString("checkout_tier", tier.name)
        bundle.putString("checkout_period", period.name)
        bundle.putString("checkout_request", requestId)
        bundle.putString("checkout_order", orderId)
    }

    companion object {
        fun restore(bundle: Bundle?): CheckoutAttempt? {
            val session = bundle?.getString("checkout_session") ?: return null
            val tier = SubscriptionTier.entries.find {
                it.name == bundle.getString("checkout_tier") && it != SubscriptionTier.FREE
            } ?: return null
            val period = SubscriptionPeriod.entries.find { it.name == bundle.getString("checkout_period") }
                ?: return null
            val request = checkoutOrderId(bundle.getString("checkout_request")) ?: return null
            return CheckoutAttempt(session, tier, period, request, checkoutOrderId(bundle.getString("checkout_order")))
        }
    }
}

internal fun checkoutOrderId(value: String?): String? =
    value?.takeIf { runCatching { UUID.fromString(it).toString() == it }.getOrDefault(false) }

internal fun checkoutConfirmationUrl(value: String?): String? {
    val uri = value?.let { runCatching { URI(it) }.getOrNull() } ?: return null
    return value.takeIf {
        uri.scheme == "https" &&
            uri.host in setOf("yookassa.ru", "yoomoney.ru") &&
            uri.userInfo == null &&
            uri.port in setOf(-1, 443)
    }
}
