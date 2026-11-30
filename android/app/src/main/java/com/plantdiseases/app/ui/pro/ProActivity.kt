package com.plantdiseases.app.ui.pro

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Bundle
import android.view.MotionEvent
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.doOnNextLayout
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
import kotlin.math.abs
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

    /** One swipeable plan: its pill tab and its card. */
    private class PlanPage(val tab: View, val card: View)

    private lateinit var pages: List<PlanPage>
    private var touchingPlans = false
    private var plansPlaced = false
    private val snapToPage = Runnable { snapToNearestPlan() }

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
        renderPeriod()
        binding.btnPeriodMonthly.setOnClickListener { setPeriod(false) }
        binding.btnPeriodYearly.setOnClickListener { setPeriod(true) }
        setUpPlanPager()
        binding.btnPlus.setOnClickListener { startPurchase(SubscriptionTier.PLUS) }
        binding.btnPro.setOnClickListener { startPurchase(SubscriptionTier.PRO) }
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

    private fun setPeriod(isYearly: Boolean) {
        if (yearly == isYearly) return
        yearly = isYearly
        renderPeriod()
        bindPlanPrices()
        renderProductChoices()
        updateActions()
    }

    private fun renderPeriod() {
        binding.btnPeriodYearly.isSelected = yearly
        binding.btnPeriodMonthly.isSelected = !yearly
    }

    /**
     * The plans sit in a row you swipe sideways: each card snaps to the centre
     * with its neighbour peeking in, and a pill tab above follows (and jumps to)
     * the card in view. Cards the account already holds drop out of the row.
     */
    private fun setUpPlanPager() {
        pages = listOf(
            PlanPage(binding.tabFree, binding.cardFree),
            PlanPage(binding.tabPlus, binding.cardPlus),
            PlanPage(binding.tabPro, binding.cardPro),
        )
        pages.forEach { page -> page.tab.setOnClickListener { scrollToPage(page) } }
        val scroller = binding.planScroller
        scroller.setOnScrollChangeListener { _, _, _, _, _ ->
            selectNearestTab()
            scroller.removeCallbacks(snapToPage)
            if (!touchingPlans) scroller.postDelayed(snapToPage, SNAP_DELAY_MS)
        }
        scroller.setOnTouchListener { _, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> touchingPlans = true
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    touchingPlans = false
                    scroller.removeCallbacks(snapToPage)
                    scroller.postDelayed(snapToPage, SNAP_DELAY_MS)
                }
            }
            false
        }
        scroller.addOnLayoutChangeListener { _, left, _, right, _, oldLeft, _, oldRight, _ ->
            if (right - left != oldRight - oldLeft) layoutPlanPager()
        }
    }

    private fun visiblePages(): List<PlanPage> = pages.filter { it.card.isVisible }

    /** Sizes the cards so one fills most of the width and the next peeks in. */
    private fun layoutPlanPager() {
        val width = binding.planScroller.width
        val shown = visiblePages()
        binding.planTabs.isVisible = shown.size > 1
        binding.planScroller.isVisible = shown.isNotEmpty()
        pages.forEach { it.tab.isVisible = it.card.isVisible }
        if (width <= 0 || shown.isEmpty()) return
        val margin = resources.getDimensionPixelSize(R.dimen.space_xs)
        val cardWidth = if (shown.size == 1) width - 2 * margin else (width * CARD_WIDTH_SHARE).toInt()
        var changed = false
        shown.forEach { page ->
            val params = page.card.layoutParams as LinearLayout.LayoutParams
            if (params.width != cardWidth) {
                params.width = cardWidth
                page.card.layoutParams = params
                changed = true
            }
        }
        val side = if (shown.size == 1) 0 else (width - cardWidth) / 2 - margin
        binding.planRow.setPadding(side.coerceAtLeast(0), 0, side.coerceAtLeast(0), 0)
        if (!plansPlaced) {
            plansPlaced = true
            fun showFirstPlan() {
                binding.planScroller.scrollTo(pageTarget(shown.first()), 0)
                selectNearestTab()
            }
            if (changed) binding.planRow.doOnNextLayout { showFirstPlan() } else showFirstPlan()
        } else {
            selectNearestTab()
        }
    }

    private fun pageTarget(page: PlanPage): Int {
        val width = binding.planScroller.width
        val max = (binding.planRow.width - width).coerceAtLeast(0)
        return (page.card.left + page.card.width / 2 - width / 2).coerceIn(0, max)
    }

    private fun nearestPage(): PlanPage? =
        visiblePages().minByOrNull { abs(pageTarget(it) - binding.planScroller.scrollX) }

    private fun selectNearestTab() {
        val nearest = nearestPage()
        pages.forEach { it.tab.isSelected = it === nearest }
    }

    private fun scrollToPage(page: PlanPage) {
        binding.planScroller.smoothScrollTo(pageTarget(page), 0)
    }

    private fun snapToNearestPlan() {
        val nearest = nearestPage() ?: return
        if (abs(pageTarget(nearest) - binding.planScroller.scrollX) > SNAP_SLOP_PX) scrollToPage(nearest)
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
        bindDescription(productFor(SubscriptionTier.PLUS), binding.tvPlusDescription)
        bindDescription(productFor(SubscriptionTier.PRO), binding.tvProDescription)
        renderPrices()
    }

    private fun bindDescription(productId: String, description: TextView) {
        val product = products[productId]
        description.text = product?.description.orEmpty()
        description.isVisible = !product?.description.isNullOrBlank()
    }

    /**
     * Never synthesize or hardcode a price: a price is RuStore's own
     * localized, currency-formatted label, shown even before buying is open. If
     * the store has no such product yet the line says the price is coming
     * instead of showing a spinner that never ends.
     */
    private fun renderPrices() {
        binding.tvPlusPrice.text = priceText(SubscriptionTier.PLUS)
        binding.tvProPrice.text = priceText(SubscriptionTier.PRO)
    }

    private fun priceText(tier: SubscriptionTier): String {
        products[productFor(tier)]?.let { return it.amountLabel }
        return when {
            !paymentClient.configuration.isComplete -> getString(R.string.plan_price_soon)
            productsLoading || resolvedCatalogFor == null -> getString(R.string.pro_price_loading)
            paymentsOpen() -> getString(R.string.pro_price_unavailable)
            else -> getString(R.string.plan_price_soon)
        }
    }

    private fun startPurchase(target: SubscriptionTier) {
        // Only a step up the ladder can be bought: Plus to Pro, never down.
        if (busy || EntitlementPolicy.tier(entitlementRepository.state.value).includes(target)) return
        val authenticated = authRepository.state.value as? AuthState.Authenticated
        if (authenticated == null) {
            // A guest may look at every plan; buying one asks for an account first.
            if (isGuest()) requestSignIn() else showMessage(R.string.pro_verification_unavailable)
            return
        }
        if (!paymentsOpen()) {
            showMessage(R.string.plan_payments_soon)
            return
        }
        val productId = productFor(target)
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
        val paymentsOpen = paymentsOpen()

        // Always tappable for a plan the account lacks: a guest's tap opens
        // sign-in, a tap before payments open says so, and only a real purchase
        // reaches the pay sheet (see startPurchase).
        fun canBuy(target: SubscriptionTier): Boolean = !busy && !tier.includes(target)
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
        binding.btnRestore.isVisible = !guest && paymentsOpen
        binding.btnRefresh.isVisible = !guest
        // Free plan card: a guest signs in here; a member sees it is their plan.
        binding.btnFreeSignIn.isVisible = guest
        binding.tvFreeGuestNote.isVisible = guest
        binding.tvFreeCurrent.isVisible = signedIn && entitlementState is EntitlementState.Ready

        when {
            !paymentsOpen -> showBillingMessage(R.string.plan_payments_soon)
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
        fun visible(cardTier: SubscriptionTier) = shouldShowPlanCard(
            hasPlan = tier.includes(cardTier),
            productId = productFor(cardTier),
            // Without payments there is no catalog, but the plan is still shown.
            paymentsOpen = paymentsOpen(),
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
        layoutPlanPager()
        renderPrices()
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

    /** Whether a plan can be bought at all: the switch is on and the build knows RuStore. */
    private fun paymentsOpen(): Boolean = ProUi.PAYMENTS_OPEN && paymentClient.configuration.isComplete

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
        // Until payments open, everyone sees the store's own prices, for display only.
        isGuest() || !paymentsOpen() -> paymentClient.configuration.productIds.toSet()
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
        renderPrices()
    }

    private fun showProductFailure(message: Int, attemptedProductIds: Set<String>) {
        products = emptyMap()
        resolvedCatalogFor = attemptedProductIds
        renderProductChoices()
        setBusy(false)
        showBillingMessage(if (paymentsOpen()) message else R.string.plan_payments_soon)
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

        /** Share of the width one plan card takes; the rest lets the next card peek in. */
        private const val CARD_WIDTH_SHARE = 0.82f
        private const val SNAP_DELAY_MS = 90L
        private const val SNAP_SLOP_PX = 2

        fun intent(context: Context): Intent = Intent(context, ProActivity::class.java)
    }
}

/**
 * A plan's card shows until the account holds it. With payments open it also
 * follows the store: only products the server allows, and, once the catalog is
 * resolved, only those RuStore returned. With payments closed there is no
 * catalog to wait for, so the plan is simply listed.
 */
internal fun shouldShowPlanCard(
    hasPlan: Boolean,
    productId: String,
    paymentsOpen: Boolean,
    allowedProductIds: Set<String>,
    catalogResolved: Boolean,
    loadedProductIds: Set<String>,
): Boolean = when {
    hasPlan -> false
    !paymentsOpen -> true
    else ->
        productId.isNotBlank() &&
            productId in allowedProductIds &&
            (!catalogResolved || productId in loadedProductIds)
}
