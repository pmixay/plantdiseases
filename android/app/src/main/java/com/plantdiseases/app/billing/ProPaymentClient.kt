package com.plantdiseases.app.billing

import android.content.Intent

data class RuStorePayConfiguration(
    val consoleAppId: String,
    val monthlyProductId: String,
    val yearlyProductId: String,
    val enabled: Boolean,
    val plusMonthlyProductId: String = "",
    val plusYearlyProductId: String = "",
) {
    val productIds: List<String>
        get() = listOf(plusMonthlyProductId, plusYearlyProductId, monthlyProductId, yearlyProductId)
            .filter(String::isNotBlank)
            .distinct()

    /** The RuStore product for one paid tier and billing period; blank when not configured. */
    fun productId(tier: SubscriptionTier, yearly: Boolean): String = when (tier) {
        SubscriptionTier.PLUS -> if (yearly) plusYearlyProductId else plusMonthlyProductId
        SubscriptionTier.PRO -> if (yearly) yearlyProductId else monthlyProductId
        SubscriptionTier.FREE -> ""
    }

    fun tierOf(productId: String): SubscriptionTier? = when (productId) {
        "" -> null
        plusMonthlyProductId, plusYearlyProductId -> SubscriptionTier.PLUS
        monthlyProductId, yearlyProductId -> SubscriptionTier.PRO
        else -> null
    }

    val isComplete: Boolean
        get() = enabled && consoleAppId.isNotBlank() && productIds.isNotEmpty()
}

data class ProStoreProduct(
    val productId: String,
    val title: String,
    val description: String,
    /** Already localized and currency-formatted by RuStore. */
    val amountLabel: String,
)

data class ProStorePurchase(
    val productId: String,
    val purchaseId: String,
    val activeHint: Boolean,
    val sandbox: Boolean,
)

enum class PaySheetTheme { LIGHT, DARK }

interface ProPaymentClient {
    val configuration: RuStorePayConfiguration

    fun loadProducts(callback: (Result<List<ProStoreProduct>>) -> Unit)

    fun purchase(
        productId: String,
        externalAccountId: String,
        theme: PaySheetTheme,
        callback: (Result<ProStorePurchase>) -> Unit,
    )

    fun restore(callback: (Result<List<ProStorePurchase>>) -> Unit)

    fun proceedIntent(intent: Intent?, theme: PaySheetTheme)
}

class PayUnavailableException(message: String, cause: Throwable? = null) : IllegalStateException(message, cause)
