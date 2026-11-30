package com.plantdiseases.app.ui.pro

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Bundle
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.isVisible
import androidx.core.view.updatePadding
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.billing.EntitlementPolicy
import com.plantdiseases.app.billing.EntitlementRepository
import com.plantdiseases.app.billing.EntitlementSnapshot
import com.plantdiseases.app.billing.EntitlementState
import com.plantdiseases.app.billing.PaySheetTheme
import com.plantdiseases.app.billing.ProPaymentClient
import com.plantdiseases.app.billing.ProStoreProduct
import com.plantdiseases.app.billing.ProStorePurchase
import com.plantdiseases.app.billing.ProUi
import com.plantdiseases.app.billing.SubscriptionTier
import com.plantdiseases.app.databinding.ActivityProBinding
import com.plantdiseases.app.ui.account.AccountActivity
import com.plantdiseases.app.util.LocaleHelper
import dagger.hilt.android.AndroidEntryPoint
import java.text.DateFormat
import java.time.Instant
import java.util.Date
import javax.inject.Inject
import kotlinx.coroutines.launch

@AndroidEntryPoint
class ProActivity : AppCompatActivity() {
    @Inject
    lateinit var authRepository: AuthRepository

    @Inject
    lateinit var entitlementRepository: EntitlementRepository

    @Inject
    lateinit var paymentClient: ProPaymentClient

    private lateinit var binding: ActivityProBinding
    private var products: Map<String, ProStoreProduct> = emptyMap()

    /** The exact server allowlist for which the RuStore catalog was resolved. */
    private var resolvedCatalogFor: Set<String>? = null
    private var productsLoading = false
    private var entitlementState: EntitlementState = EntitlementState.Checking()
    private var busy = false

    /** The billing period the plan cards show; yearly is the default offer. */
    private var yearly = true

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!ProUi.ENABLED) {
            // Reachable through the exported pay-return link even with every
            // in-app entry point hidden.
            finish()
            return
        }
        binding = ActivityProBinding.inflate(layoutInflater)
        setContentView(binding.root)
        ViewCompat.setOnApplyWindowInsetsListener(binding.root) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            view.updatePadding(top = bars.top)
            binding.proScroll.updatePadding(bottom = bars.bottom)
            insets
        }
        binding.toolbar.setNavigationOnClickListener { finish() }
        binding.btnFreeSignIn.setOnClickListener { startActivity(AccountActivity.intent(this)) }
        yearly = savedInstanceState?.getBoolean(STATE_YEARLY, true) ?: true
        binding.togglePeriod.check(
            if (yearly) R.id.btn_period_yearly else R.id.btn_period_monthly,
        )
        binding.togglePeriod.addOnButtonCheckedListener { _, checkedId, isChecked ->
            if (!isChecked) return@addOnButtonCheckedListener
            yearly = checkedId == R.id.btn_period_yearly
            bindPlanPrices()
            renderProductChoices()
            updateActions()
        }
        binding.btnPlus.setOnClickListener { startPurchase(productFor(SubscriptionTier.PLUS)) }
        binding.btnPro.setOnClickListener { startPurchase(productFor(SubscriptionTier.PRO)) }
        binding.btnRestore.setOnClickListener { restorePurchase() }
        binding.btnRefresh.setOnClickListener { refreshEntitlement() }
        binding.btnManageSubscription.setOnClickListener { openSubscriptionManagement() }

        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                entitlementRepository.state.collect { state ->
                    entitlementState = state
                    renderEntitlement()
                    loadProductsWhenVerified()
                }
            }
        }
        if (savedInstanceState == null) paymentClient.proceedIntent(intent, payTheme())
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(STATE_YEARLY, yearly)
    }

    private fun productFor(tier: SubscriptionTier): String =
        paymentClient.configuration.productId(tier, yearly)

    private fun currentTier(): SubscriptionTier = EntitlementPolicy.tier(entitlementState)

    override fun onResume() {
        super.onResume()
        entitlementRepository.refreshInBackground()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        paymentClient.proceedIntent(intent, payTheme())
        entitlementRepository.refreshInBackground()
    }

    private fun loadProductsWhenVerified() {
        if (EntitlementPolicy.isActivePro(entitlementState)) return
        val allowedProductIds = offeredProductIds()
        if (allowedProductIds.isEmpty()) {
            invalidateProductCatalog()
            renderProductChoices()
            return
        }
        if (productsLoading || resolvedCatalogFor == allowedProductIds) return
        productsLoading = true
        setBusy(true)
        paymentClient.loadProducts { result ->
            onUi {
                productsLoading = false
                setBusy(false)
                result.onSuccess { storeProducts ->
                    products = storeProducts
                        .filter {
                            it.productId in allowedProductIds && it.amountLabel.isNotBlank()
                        }
                        .associateBy(ProStoreProduct::productId)
                    resolvedCatalogFor = allowedProductIds
                    bindPlanPrices()
                    renderProductChoices()
                    if (products.isEmpty()) {
                        showProductFailure(R.string.pro_pay_unavailable, allowedProductIds)
                    } else {
                        updateActions()
                    }
                }.onFailure {
                    showProductFailure(R.string.pro_pay_unavailable, allowedProductIds)
                }
            }
        }
    }

    private fun bindPlanPrices() {
        if (resolvedCatalogFor == null) return
        bindProduct(productFor(SubscriptionTier.PLUS), binding.tvPlusDescription, binding.tvPlusPrice)
        bindProduct(productFor(SubscriptionTier.PRO), binding.tvProDescription, binding.tvProPrice)
    }

    private fun bindProduct(productId: String, description: TextView, price: TextView) {
        val product = products[productId]
        description.text = product?.description.orEmpty()
        description.isVisible = !product?.description.isNullOrBlank()
        // Never synthesize or hardcode a price: amountLabel is already
        // localized and currency-formatted by RuStore.
        price.text = product?.amountLabel ?: getString(R.string.pro_price_unavailable)
    }

    private fun startPurchase(productId: String) {
        val target = paymentClient.configuration.tierOf(productId) ?: return
        // Only a step up the ladder can be bought: Plus to Pro, never down.
        if (busy || EntitlementPolicy.tier(entitlementRepository.state.value).includes(target)) return
        val authenticated = authRepository.state.value as? AuthState.Authenticated
        if (authenticated == null) {
            // A guest may look at every plan; buying one asks for an account first.
            if (isGuest()) requestSignIn() else showMessage(R.string.pro_verification_unavailable)
            return
        }
        val snapshot = billingReadySnapshot()
        val externalId = snapshot?.billingExternalId
        if (
            snapshot == null ||
            externalId.isNullOrBlank() ||
            productId !in allowedProductIds(snapshot) ||
            productId !in products
        ) {
            showMessage(R.string.pro_verification_unavailable)
            return
        }
        setBusy(true)
        paymentClient.purchase(productId, externalId, payTheme()) { result ->
            onUi {
                result.onSuccess(::verifyPurchase)
                    .onFailure {
                        setBusy(false)
                        showMessage(R.string.pro_purchase_failed)
                    }
            }
        }
    }

    private fun verifyPurchase(purchase: ProStorePurchase) {
        lifecycleScope.launch {
            entitlementRepository.verifyRustorePurchase(
                productId = purchase.productId,
                purchaseId = purchase.purchaseId,
                sandbox = purchase.sandbox,
            ).onSuccess { snapshot ->
                showMessage(
                    if (EntitlementPolicy.isActivePaid(EntitlementState.Ready(snapshot))) {
                        R.string.pro_purchase_verified
                    } else {
                        R.string.pro_purchase_pending
                    },
                )
            }.onFailure {
                showMessage(R.string.pro_verification_unavailable)
            }
            setBusy(false)
        }
    }

    private fun restorePurchase() {
        if (authRepository.state.value !is AuthState.Authenticated) {
            requestSignIn()
            return
        }
        val snapshot = billingReadySnapshot()
        if (snapshot == null) {
            showMessage(R.string.pro_verification_unavailable)
            return
        }
        val allowedProductIds = allowedProductIds(snapshot)
        if (allowedProductIds.isEmpty()) {
            showMessage(R.string.pro_verification_unavailable)
            return
        }
        setBusy(true)
        paymentClient.restore { result ->
            onUi {
                result.onSuccess { purchases ->
                    val candidates = purchases
                        .filter { it.productId in allowedProductIds }
                        .sortedByDescending(ProStorePurchase::activeHint)
                    if (candidates.isEmpty()) {
                        setBusy(false)
                        showMessage(R.string.pro_restore_empty)
                    } else {
                        verifyRestoredPurchases(candidates)
                    }
                }.onFailure {
                    setBusy(false)
                    showMessage(R.string.pro_restore_failed)
                }
            }
        }
    }

    private fun verifyRestoredPurchases(purchases: List<ProStorePurchase>) {
        lifecycleScope.launch {
            val restored = purchases.any { purchase ->
                val snapshot = entitlementRepository.verifyRustorePurchase(
                    productId = purchase.productId,
                    purchaseId = purchase.purchaseId,
                    sandbox = purchase.sandbox,
                ).getOrNull()
                snapshot != null &&
                    EntitlementPolicy.isActivePaid(EntitlementState.Ready(snapshot))
            }
            setBusy(false)
            showMessage(if (restored) R.string.pro_restore_success else R.string.pro_restore_failed)
        }
    }

    private fun refreshEntitlement() {
        if (authRepository.state.value !is AuthState.Authenticated) {
            requestSignIn()
            return
        }
        if (busy) return
        invalidateProductCatalog()
        renderProductChoices()
        setBusy(true)
        lifecycleScope.launch {
            entitlementRepository.refresh()
                .onSuccess { showMessage(R.string.pro_refresh_success) }
                .onFailure { showMessage(R.string.pro_verification_unavailable) }
            setBusy(false)
        }
    }

    private fun renderEntitlement() {
        val tier = currentTier()
        val snapshot = EntitlementPolicy.snapshot(entitlementState)
        val (activeRes, untilRes) = when (tier) {
            SubscriptionTier.PRO -> R.string.pro_status_active to R.string.pro_status_active_until
            else -> R.string.plan_status_plus_active to R.string.plan_status_plus_active_until
        }
        binding.tvPlanStatus.text = when {
            tier != SubscriptionTier.FREE && snapshot?.validUntil != null ->
                formatActiveUntil(snapshot.validUntil, activeRes, untilRes)
            tier != SubscriptionTier.FREE -> getString(activeRes)
            entitlementState is EntitlementState.Checking -> getString(R.string.pro_status_checking)
            entitlementState is EntitlementState.Unavailable -> getString(R.string.pro_status_unavailable)
            else -> getString(R.string.pro_status_free)
        }
        renderProductChoices()
        binding.btnManageSubscription.isVisible = snapshot?.let { entitlement ->
            SubscriptionTier.fromPlan(entitlement.plan) != SubscriptionTier.FREE &&
                entitlement.status.lowercase() !in setOf("none", "pending")
        } == true
        updateActions()
    }

    private fun formatActiveUntil(raw: String, activeRes: Int, untilRes: Int): String = runCatching {
        val formatted = DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date.from(Instant.parse(raw)))
        getString(untilRes, formatted)
    }.getOrDefault(getString(activeRes))

    private fun updateActions() {
        val tier = currentTier()
        val guest = isGuest()
        val signedIn = authRepository.state.value is AuthState.Authenticated
        val allowedProducts = offeredProductIds()
        val serverReady = billingReadySnapshot() != null && allowedProducts.isNotEmpty()
        fun canBuy(target: SubscriptionTier): Boolean {
            val productId = productFor(target)
            // A guest's tap is allowed: it opens sign-in instead of the payment sheet.
            val accountReady = guest || (signedIn && serverReady)
            return !busy &&
                !tier.includes(target) &&
                accountReady &&
                productId in products &&
                productId in allowedProducts
        }
        binding.btnPlus.isEnabled = canBuy(SubscriptionTier.PLUS)
        binding.btnPro.isEnabled = canBuy(SubscriptionTier.PRO)
        binding.btnPro.setText(
            if (tier == SubscriptionTier.PLUS) R.string.plan_upgrade_to_pro else R.string.pro_subscribe,
        )
        binding.btnRestore.isEnabled =
            !busy &&
            signedIn &&
            serverReady &&
            paymentClient.configuration.isComplete
        binding.btnRefresh.isEnabled = !busy && signedIn
        // Restore and refresh only make sense for an account.
        binding.btnRestore.isVisible = !guest
        binding.btnRefresh.isVisible = !guest
        // Free plan card: a guest signs in here; a member sees it is their plan.
        binding.btnFreeSignIn.isVisible = guest
        binding.tvFreeGuestNote.isVisible = guest
        binding.tvFreeCurrent.isVisible = signedIn && entitlementState is EntitlementState.Ready

        when {
            !paymentClient.configuration.isComplete -> showBillingMessage(R.string.pro_pay_unconfigured)
            guest -> showBillingMessage(R.string.pro_sign_in_required)
            entitlementState is EntitlementState.Checking ->
                showBillingMessage(R.string.pro_status_checking)
            entitlementState is EntitlementState.Unavailable ->
                showBillingMessage(R.string.pro_verification_unavailable)
            !serverReady -> showBillingMessage(R.string.pro_pay_unavailable)
            else -> binding.tvBillingMessage.isVisible = false
        }
    }

    private fun renderProductChoices() {
        val tier = currentTier()
        val allowedProducts = offeredProductIds()
        val catalogResolved = resolvedCatalogFor == allowedProducts
        val loadedProducts = products.keys
        fun visible(cardTier: SubscriptionTier) = shouldShowProProductCard(
            // A card for a plan the account already has (or exceeds) never shows.
            activePro = tier.includes(cardTier),
            productId = productFor(cardTier),
            allowedProductIds = allowedProducts,
            catalogResolved = catalogResolved,
            loadedProductIds = loadedProducts,
        )
        val plusVisible = visible(SubscriptionTier.PLUS)
        val proVisible = visible(SubscriptionTier.PRO)
        binding.cardPlus.isVisible = plusVisible
        binding.cardPro.isVisible = proVisible
        val anyVisible = plusVisible || proVisible
        // The Free card shows until a paid plan is active.
        val freeVisible = tier == SubscriptionTier.FREE
        binding.cardFree.isVisible = freeVisible
        binding.tvChoosePlan.isVisible = anyVisible || freeVisible
        binding.togglePeriod.isVisible = anyVisible
        binding.tvPeriodHint.isVisible = anyVisible && yearly
    }

    /** Only a fresh, canonical response may authorize a charge or restore. */
    private fun billingReadySnapshot(): EntitlementSnapshot? =
        // Read the repository synchronously at the action boundary. The UI's
        // collected copy can be one main-loop turn behind a refresh that just
        // moved Ready to Checking/Unavailable.
        EntitlementPolicy.billingSnapshotOrNull(entitlementRepository.state.value)
            ?.takeIf { paymentClient.configuration.isComplete }

    private fun allowedProductIds(snapshot: EntitlementSnapshot): Set<String> =
        snapshot.products.toSet().intersect(paymentClient.configuration.productIds.toSet())

    /** No account: not signed in, or signed in but still choosing a nickname. */
    private fun isGuest(): Boolean = authRepository.state.value.let {
        it is AuthState.Guest || it is AuthState.ProfileRequired
    }

    /**
     * The products whose cards and prices are shown. A guest sees the build's
     * own catalog, for display only: buying asks them to sign in first. An
     * account sees only what the server's fresh entitlement response allows.
     */
    private fun offeredProductIds(): Set<String> = when {
        !paymentClient.configuration.isComplete -> emptySet()
        isGuest() -> paymentClient.configuration.productIds.toSet()
        else -> billingReadySnapshot()?.let(::allowedProductIds).orEmpty()
    }

    private fun requestSignIn() {
        showBillingMessage(R.string.pro_sign_in_required)
        startActivity(AccountActivity.intent(this))
    }

    private fun invalidateProductCatalog() {
        products = emptyMap()
        resolvedCatalogFor = null
        binding.tvPlusDescription.text = ""
        binding.tvPlusDescription.isVisible = false
        binding.tvProDescription.text = ""
        binding.tvProDescription.isVisible = false
        binding.tvPlusPrice.setText(R.string.pro_price_loading)
        binding.tvProPrice.setText(R.string.pro_price_loading)
    }

    private fun showProductFailure(message: Int, attemptedProductIds: Set<String>) {
        products = emptyMap()
        resolvedCatalogFor = attemptedProductIds
        binding.tvPlusPrice.setText(R.string.pro_price_unavailable)
        binding.tvProPrice.setText(R.string.pro_price_unavailable)
        renderProductChoices()
        setBusy(false)
        showBillingMessage(message)
    }

    private fun openSubscriptionManagement() {
        try {
            startActivity(
                Intent(
                    Intent.ACTION_VIEW,
                    Uri.parse("rustore://profile/subscriptions"),
                ),
            )
        } catch (_: ActivityNotFoundException) {
            try {
                startActivity(
                    Intent(
                        Intent.ACTION_VIEW,
                        Uri.parse(
                            "https://www.rustore.ru/help/users/purchases-and-returns/" +
                                "subscription-management",
                        ),
                    ),
                )
            } catch (_: ActivityNotFoundException) {
                Toast.makeText(this, R.string.pro_manage_unavailable, Toast.LENGTH_LONG).show()
            }
        }
    }

    private fun showBillingMessage(message: Int) {
        binding.tvBillingMessage.setText(message)
        binding.tvBillingMessage.isVisible = true
    }

    private fun showMessage(message: Int) {
        showBillingMessage(message)
        Toast.makeText(this, message, Toast.LENGTH_LONG).show()
    }

    private fun setBusy(value: Boolean) {
        busy = value
        binding.progress.isVisible = value
        updateActions()
    }

    private fun payTheme(): PaySheetTheme = if (
        resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
        Configuration.UI_MODE_NIGHT_YES
    ) {
        PaySheetTheme.DARK
    } else {
        PaySheetTheme.LIGHT
    }

    private fun onUi(block: () -> Unit) {
        runOnUiThread {
            if (!isFinishing && !isDestroyed) block()
        }
    }

    companion object {
        private const val STATE_YEARLY = "pro.yearly"

        fun intent(context: Context): Intent = Intent(context, ProActivity::class.java)
    }
}

internal fun shouldShowProProductCard(
    activePro: Boolean,
    productId: String,
    allowedProductIds: Set<String>,
    catalogResolved: Boolean,
    loadedProductIds: Set<String>,
): Boolean =
    !activePro &&
        productId.isNotBlank() &&
        productId in allowedProductIds &&
        (!catalogResolved || productId in loadedProductIds)
