package com.plantdiseases.app.billing

import ru.rustore.sdk.pay.RuStorePayClient
import ru.rustore.sdk.pay.model.ProductType
import ru.rustore.sdk.pay.model.SubscriptionPurchase
import ru.rustore.sdk.pay.model.SubscriptionPurchaseStatus

/** Thin optional-integration adapter over RuStore Pay SDK 11.1.0. */
class RuStoreProPaymentClient(
    override val configuration: RuStorePayConfiguration,
) : ProPaymentClient {

    override fun restore(callback: (Result<List<ProStorePurchase>>) -> Unit) {
        if (!configuration.isComplete) return callback(unconfigured())
        sdkCall(callback) { client ->
            client.getPurchaseInteractor().getPurchases(productType = ProductType.SUBSCRIPTION)
                .addOnSuccessListener { purchases ->
                    callback(
                        Result.success(
                            purchases.filterIsInstance<SubscriptionPurchase>()
                                .filter { purchase ->
                                    purchase.productId.value in configuration.productIds
                                }
                                .map { purchase ->
                                    ProStorePurchase(
                                        productId = purchase.productId.value,
                                        purchaseId = purchase.purchaseId.value,
                                        activeHint = purchase.status in ACTIVE_SUBSCRIPTION_STATUSES,
                                        sandbox = purchase.sandbox,
                                    )
                                },
                        ),
                    )
                }
                .addOnFailureListener { callback(Result.failure(PayUnavailableException("Restore unavailable", it))) }
        }
    }

    private fun <T> sdkCall(
        callback: (Result<T>) -> Unit,
        block: (RuStorePayClient) -> Unit,
    ) {
        runCatching { block(RuStorePayClient.instance) }
            .onFailure { callback(Result.failure(PayUnavailableException("RuStore Pay is unavailable", it))) }
    }

    private fun <T> unconfigured(): Result<T> =
        Result.failure(PayUnavailableException("RuStore Pay is not configured"))

    private companion object {
        val ACTIVE_SUBSCRIPTION_STATUSES = setOf(
            SubscriptionPurchaseStatus.ACTIVE,
            SubscriptionPurchaseStatus.PAUSED,
        )
    }
}
