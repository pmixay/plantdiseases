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

/** Display-only amounts compiled into the APK from the account-server catalog. */
object SubscriptionCatalog {
    fun price(tier: SubscriptionTier, period: SubscriptionPeriod, locale: Locale): String {
        val monthly = period == SubscriptionPeriod.MONTH
        val minor = when (tier) {
            SubscriptionTier.PLUS ->
                if (monthly) BuildConfig.SUBSCRIPTION_PLUS_MONTH_MINOR else BuildConfig.SUBSCRIPTION_PLUS_YEAR_MINOR
            SubscriptionTier.PRO ->
                if (monthly) BuildConfig.SUBSCRIPTION_PRO_MONTH_MINOR else BuildConfig.SUBSCRIPTION_PRO_YEAR_MINOR
            SubscriptionTier.FREE -> error("The free plan has no checkout price")
        }
        return formatRubles(minor, locale)
    }

    internal fun formatRubles(minor: Int, locale: Locale): String =
        NumberFormat.getCurrencyInstance(locale).apply {
            currency = Currency.getInstance(BuildConfig.SUBSCRIPTION_CURRENCY)
            minimumFractionDigits = 0
            maximumFractionDigits = 2
        }.format(BigDecimal.valueOf(minor.toLong(), 2))
}
