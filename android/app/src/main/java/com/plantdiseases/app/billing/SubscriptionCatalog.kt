package com.plantdiseases.app.billing

import com.plantdiseases.app.BuildConfig
import java.math.BigDecimal
import java.text.NumberFormat
import java.util.Currency
import java.util.Locale

enum class SubscriptionPeriod(val wireName: String) {
    MONTH("month"),
    YEAR("year"),
}

/** Display-only prices, compiled offline from the shared account-server catalog. */
object SubscriptionCatalog {
    const val PLAN = "pro"

    fun price(period: SubscriptionPeriod, locale: Locale): String {
        val minor = when (period) {
            SubscriptionPeriod.MONTH -> BuildConfig.SUBSCRIPTION_PRO_MONTH_MINOR
            SubscriptionPeriod.YEAR -> BuildConfig.SUBSCRIPTION_PRO_YEAR_MINOR
        }
        return NumberFormat.getCurrencyInstance(locale).apply {
            currency = Currency.getInstance(BuildConfig.SUBSCRIPTION_CURRENCY)
            minimumFractionDigits = 0
            maximumFractionDigits = 2
        }.format(BigDecimal.valueOf(minor.toLong(), 2))
    }
}
