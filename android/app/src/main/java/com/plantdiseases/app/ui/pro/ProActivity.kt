package com.plantdiseases.app.ui.pro

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.MotionEvent
import android.view.View
import android.widget.LinearLayout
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
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.billing.EntitlementPolicy
import com.plantdiseases.app.billing.EntitlementRepository
import com.plantdiseases.app.billing.EntitlementSnapshot
import com.plantdiseases.app.billing.EntitlementState
import com.plantdiseases.app.billing.ProPaymentClient
import com.plantdiseases.app.billing.ProStorePurchase
import com.plantdiseases.app.billing.ProUi
import com.plantdiseases.app.billing.SubscriptionCatalog
import com.plantdiseases.app.billing.SubscriptionPeriod
import com.plantdiseases.app.billing.SubscriptionTier
import com.plantdiseases.app.data.account.AccountApi
import com.plantdiseases.app.data.account.AccountApiException
import com.plantdiseases.app.data.account.YooKassaCheckout
import com.plantdiseases.app.databinding.ActivityProBinding
import com.plantdiseases.app.ui.account.AccountActivity
import com.plantdiseases.app.util.LocaleHelper
import dagger.hilt.android.AndroidEntryPoint
import java.text.DateFormat
import java.time.Instant
import java.util.Date
import java.util.Locale
import javax.inject.Inject
import kotlin.math.abs
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

@AndroidEntryPoint
class ProActivity : AppCompatActivity() {
    @Inject
    lateinit var authRepository: AuthRepository

    @Inject
    lateinit var entitlementRepository: EntitlementRepository

    @Inject
    lateinit var paymentClient: ProPaymentClient

    @Inject
    lateinit var accountApi: AccountApi

    private lateinit var binding: ActivityProBinding
    private var checkout: CheckoutAttempt? = null
    private var entitlementState: EntitlementState = EntitlementState.Checking()
    private var busy = false

    /** The billing period the plan cards show; yearly is the default offer. */
    private var yearly = true

    private lateinit var planCards: List<View>
    private var touchingPlans = false
    private var plansPlaced = false
    private val snapToPage = Runnable { snapToNearestPlan() }

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!ProUi.ENABLED) {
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
        checkout = CheckoutAttempt.restore(savedInstanceState)
        renderPrices()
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
                }
            }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(STATE_YEARLY, yearly)
        checkout?.save(outState)
    }

    private fun setPeriod(isYearly: Boolean) {
        if (yearly == isYearly) return
        yearly = isYearly
        renderPeriod()
        renderProductChoices()
        updateActions()
    }

    private fun renderPeriod() {
        binding.btnPeriodYearly.isSelected = yearly
        binding.btnPeriodMonthly.isSelected = !yearly
        binding.tvPeriodHint.setText(if (yearly) R.string.pro_yearly_hint else R.string.plan_monthly_hint)
    }

    /**
     * The plans sit in a row you swipe sideways: each card snaps to the centre
     * with its neighbour peeking in. Cards the account already holds drop out of
     * the row.
     */
    private fun setUpPlanPager() {
        planCards = listOf(binding.cardFree, binding.cardPlus, binding.cardPro)
        val scroller = binding.planScroller
        scroller.setOnScrollChangeListener { _, _, _, _, _ ->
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

    private fun visibleCards(): List<View> = planCards.filter { it.isVisible }

    /** Sizes the cards so one fills most of the width and the next peeks in. */
    private fun layoutPlanPager() {
        val width = binding.planScroller.width
        val shown = visibleCards()
        binding.planScroller.isVisible = shown.isNotEmpty()
        if (width <= 0 || shown.isEmpty()) return
        val margin = resources.getDimensionPixelSize(R.dimen.space_xs)
        val cardWidth = if (shown.size == 1) width - 2 * margin else (width * CARD_WIDTH_SHARE).toInt()
        var changed = false
        shown.forEach { card ->
            val params = card.layoutParams as LinearLayout.LayoutParams
            if (params.width != cardWidth) {
                params.width = cardWidth
                card.layoutParams = params
                changed = true
            }
        }
        val side = if (shown.size == 1) 0 else (width - cardWidth) / 2 - margin
        binding.planRow.setPadding(side.coerceAtLeast(0), 0, side.coerceAtLeast(0), 0)
        if (!plansPlaced) {
            plansPlaced = true
            fun showFirstPlan() = binding.planScroller.scrollTo(pageTarget(shown.first()), 0)
            if (changed) binding.planRow.doOnNextLayout { showFirstPlan() } else showFirstPlan()
        }
    }

    private fun pageTarget(card: View): Int {
        val width = binding.planScroller.width
        val max = (binding.planRow.width - width).coerceAtLeast(0)
        return (card.left + card.width / 2 - width / 2).coerceIn(0, max)
    }

    private fun snapToNearestPlan() {
        val scroller = binding.planScroller
        val target = visibleCards().map(::pageTarget).minByOrNull { abs(it - scroller.scrollX) } ?: return
        if (abs(target - scroller.scrollX) > SNAP_SLOP_PX) scroller.smoothScrollTo(target, 0)
    }

    private fun currentTier(): SubscriptionTier = EntitlementPolicy.tier(entitlementState)

    private fun sessionId(): String? =
        (authRepository.state.value as? AuthState.Authenticated)?.session?.sessionId

    override fun onResume() {
        super.onResume()
        if (!::binding.isInitialized) return
        if (ProUi.PAYMENTS_OPEN && sessionId() != null && !busy) {
            refreshEntitlement()
        } else {
            entitlementRepository.refreshInBackground()
        }
    }

    private fun billingPeriod(): SubscriptionPeriod =
        if (yearly) SubscriptionPeriod.YEAR else SubscriptionPeriod.MONTH

    private fun renderPrices() {
        val locale = Locale.forLanguageTag(LocaleHelper.getSavedLanguage(this))
        binding.tvPlusPrice.text = SubscriptionCatalog.price(SubscriptionTier.PLUS, billingPeriod(), locale)
        binding.tvProPrice.text = SubscriptionCatalog.price(SubscriptionTier.PRO, billingPeriod(), locale)
    }

    private fun startPurchase(target: SubscriptionTier) {
        if (busy || EntitlementPolicy.tier(entitlementRepository.state.value).includes(target)) return
        val owner = sessionId()
        if (owner == null) {
            if (isGuest()) requestSignIn() else showMessage(R.string.pro_verification_unavailable)
            return
        }
        if (!ProUi.PAYMENTS_OPEN) {
            showMessage(R.string.plan_payments_soon)
            return
        }
        val period = billingPeriod()
        val prior = checkout?.takeIf { it.sessionId == owner }
        val attempt = prior?.takeIf { it.tier == target && it.period == period }
            ?: CheckoutAttempt(owner, target, period).also { checkout = it }
        runCheckout {
            val result = withTimeoutOrNull(PAYMENT_TIMEOUT_MS) {
                authRepository.authenticatedCall(owner) { token ->
                    accountApi.startYooKassaCheckout(token, target.name.lowercase(), period.wireName, attempt.requestId)
                }
            }
            handleCheckout(attempt, result, openConfirmation = true)
        }
    }

    private suspend fun handleCheckout(
        attempt: CheckoutAttempt,
        result: Result<YooKassaCheckout>?,
        openConfirmation: Boolean,
    ) {
        if (sessionId() != attempt.sessionId) return
        val response = result?.getOrNull()
        if (response == null) {
            val error = result?.exceptionOrNull() as? AccountApiException
            val message = when {
                error?.errorCode == "yookassa_unavailable" || (openConfirmation && error?.statusCode == 404) ->
                    R.string.plan_payments_soon
                error?.statusCode == 409 -> R.string.plan_payment_conflict
                else -> R.string.pro_purchase_failed
            }
            showMessage(message)
            return
        }
        val orderId = checkoutOrderId(response.orderId)
        if (orderId == null || (attempt.orderId != null && orderId != attempt.orderId)) {
            showMessage(R.string.pro_purchase_failed)
            return
        }
        checkout = attempt.copy(orderId = orderId)
        when (response.status) {
            "pending", "waiting_for_capture" -> {
                showMessage(R.string.pro_purchase_pending)
                if (openConfirmation && response.status == "pending") {
                    confirmCheckout(attempt, response)
                }
            }
            "canceled" -> {
                checkout = null
                showMessage(R.string.plan_payment_canceled)
            }
            "succeeded" -> {
                // A successful order is not the entitlement. Refresh it from the account API.
                if (refreshAccess(attempt.tier)) checkout = null
            }
            else -> showMessage(R.string.pro_purchase_failed)
        }
    }

    private fun confirmCheckout(attempt: CheckoutAttempt, response: YooKassaCheckout) {
        val url = checkoutConfirmationUrl(response.confirmationUrl)
        val amount = response.confirmationAmount(attempt)
        if (url == null || amount == null) {
            showMessage(R.string.pro_purchase_failed)
            return
        }
        val period = getString(
            if (attempt.period == SubscriptionPeriod.YEAR) R.string.pro_yearly else R.string.pro_monthly,
        )
        val locale = Locale.forLanguageTag(LocaleHelper.getSavedLanguage(this))
        val price = SubscriptionCatalog.formatRubles(amount, locale)
        val planName = attempt.tier.name.lowercase().replaceFirstChar(Char::uppercase)
        MaterialAlertDialogBuilder(this)
            .setTitle(R.string.pro_subscribe)
            .setMessage(getString(R.string.plan_confirm_payment, planName, period, price))
            .setNegativeButton(android.R.string.cancel, null)
            .setPositiveButton(R.string.pro_subscribe) { _, _ ->
                if (sessionId() == attempt.sessionId && checkout?.orderId == response.orderId) openCheckout(url)
            }
            .show()
    }

    private fun openCheckout(url: String) {
        try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
        } catch (_: ActivityNotFoundException) {
            showMessage(R.string.pro_purchase_failed)
        }
    }

    private fun runCheckout(action: suspend () -> Unit) {
        setBusy(true)
        lifecycleScope.launch {
            try {
                action()
            } finally {
                setBusy(false)
            }
        }
    }

    private fun restorePurchase() {
        if (busy) return
        val owner = sessionId()
        if (owner == null) {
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
                if (sessionId() != owner) {
                    setBusy(false)
                    return@onUi
                }
                result.onSuccess { purchases ->
                    val candidates = purchases
                        .filter { it.productId in allowedProductIds }
                        .sortedByDescending(ProStorePurchase::activeHint)
                    if (candidates.isEmpty()) {
                        setBusy(false)
                        showMessage(R.string.pro_restore_empty)
                    } else {
                        verifyRestoredPurchases(owner, candidates)
                    }
                }.onFailure {
                    setBusy(false)
                    showMessage(R.string.pro_restore_failed)
                }
            }
        }
    }

    private fun verifyRestoredPurchases(owner: String, purchases: List<ProStorePurchase>) {
        lifecycleScope.launch {
            var restored = false
            for (purchase in purchases) {
                if (sessionId() != owner) break
                val snapshot = entitlementRepository.verifyRustorePurchase(
                    expectedSessionId = owner,
                    productId = purchase.productId,
                    purchaseId = purchase.purchaseId,
                    sandbox = purchase.sandbox,
                ).getOrNull()
                if (snapshot != null && EntitlementPolicy.isActivePaid(EntitlementState.Ready(snapshot))) {
                    restored = true
                }
            }
            setBusy(false)
            if (sessionId() == owner) {
                showMessage(if (restored) R.string.pro_restore_success else R.string.pro_restore_failed)
            }
        }
    }

    private fun refreshEntitlement() {
        if (busy) return
        val owner = sessionId()
        if (owner == null) {
            if (isGuest()) requestSignIn()
            return
        }
        val attempt = checkout
        val orderId = attempt?.orderId
        runCheckout {
            if (!ProUi.PAYMENTS_OPEN) {
                refreshAccess()
            } else if (attempt?.sessionId == owner && orderId != null) {
                val result = withTimeoutOrNull(PAYMENT_TIMEOUT_MS) {
                    authRepository.authenticatedCall(owner) { token ->
                        accountApi.yooKassaCheckoutStatus(token, orderId)
                    }
                }
                handleCheckout(attempt, result, openConfirmation = false)
            } else {
                val result = withTimeoutOrNull(PAYMENT_TIMEOUT_MS) {
                    authRepository.authenticatedCall(owner) { token -> accountApi.currentYooKassaCheckout(token) }
                }
                val response = result?.getOrNull()
                val restored = response?.let { CheckoutAttempt.fromOrder(owner, it) }
                if (sessionId() != owner) return@runCheckout
                if (response != null && restored != null) {
                    handleCheckout(restored, Result.success(response), openConfirmation = false)
                } else {
                    refreshAccess()
                }
            }
        }
    }

    private suspend fun refreshAccess(target: SubscriptionTier? = null): Boolean {
        val result = withTimeoutOrNull(PAYMENT_TIMEOUT_MS) { entitlementRepository.refresh() }
        val snapshot = result?.getOrNull()
        val message = when {
            snapshot == null -> R.string.pro_verification_unavailable
            target == null -> R.string.pro_refresh_success
            EntitlementPolicy.tier(EntitlementState.Ready(snapshot)).includes(target) -> R.string.pro_purchase_verified
            else -> R.string.pro_purchase_pending
        }
        showMessage(message)
        return snapshot != null && (target == null || message == R.string.pro_purchase_verified)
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
        binding.btnManageSubscription.isVisible = snapshot?.rustoreActive == true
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
        val canRestore = billingReadySnapshot()?.let(::allowedProductIds).orEmpty().isNotEmpty()

        // Always tappable for a plan the account lacks: a guest's tap opens
        // sign-in, a tap before payments open says so, and only a real purchase
        // reaches the pay sheet (see startPurchase).
        fun canBuy(target: SubscriptionTier): Boolean = !busy && !tier.includes(target)
        binding.btnPlus.isEnabled = canBuy(SubscriptionTier.PLUS)
        binding.btnPro.isEnabled = canBuy(SubscriptionTier.PRO)
        binding.btnPro.setText(
            if (tier == SubscriptionTier.PLUS) R.string.plan_upgrade_to_pro else R.string.pro_subscribe,
        )
        binding.btnRestore.isEnabled = !busy && signedIn && canRestore
        binding.btnRefresh.isEnabled = !busy && signedIn
        // Restore and refresh only make sense for an account.
        binding.btnRestore.isVisible = signedIn && canRestore
        binding.btnRefresh.isVisible = !guest
        // Free plan card: a guest signs in here; a member sees it is their plan.
        binding.btnFreeSignIn.isVisible = guest
        binding.tvFreeGuestNote.isVisible = guest
        binding.tvFreeCurrent.isVisible = signedIn && entitlementState is EntitlementState.Ready

        when {
            !ProUi.PAYMENTS_OPEN -> showBillingMessage(R.string.plan_payments_soon)
            guest -> showBillingMessage(R.string.pro_sign_in_required)
            entitlementState is EntitlementState.Checking ->
                showBillingMessage(R.string.pro_status_checking)
            entitlementState is EntitlementState.Unavailable ->
                showBillingMessage(R.string.pro_verification_unavailable)
            else -> binding.tvBillingMessage.isVisible = false
        }
    }

    private fun renderProductChoices() {
        val tier = currentTier()
        val plusVisible = shouldShowPlanCard(tier, SubscriptionTier.PLUS)
        val proVisible = shouldShowPlanCard(tier, SubscriptionTier.PRO)
        binding.cardPlus.isVisible = plusVisible
        binding.cardPro.isVisible = proVisible
        val anyVisible = plusVisible || proVisible
        // The Free card shows until a paid plan is active.
        val freeVisible = tier == SubscriptionTier.FREE
        binding.cardFree.isVisible = freeVisible
        binding.tvChoosePlan.isVisible = anyVisible || freeVisible
        binding.togglePeriod.isVisible = anyVisible
        binding.tvPeriodHint.isVisible = anyVisible
        layoutPlanPager()
        renderPrices()
    }

    /** Only a fresh, canonical response may authorize restoration. */
    private fun billingReadySnapshot(): EntitlementSnapshot? =
        // Read the repository synchronously at the action boundary. The UI's
        // collected copy can be one main-loop turn behind a refresh that just
        // moved Ready to Checking/Unavailable.
        EntitlementPolicy.rustoreRestoreSnapshotOrNull(entitlementRepository.state.value)
            ?.takeIf { paymentClient.configuration.isComplete }

    private fun allowedProductIds(snapshot: EntitlementSnapshot): Set<String> =
        snapshot.rustoreRestoreProducts.toSet().intersect(paymentClient.configuration.productIds.toSet())

    /** No account: not signed in, or signed in but still choosing a nickname. */
    private fun isGuest(): Boolean = authRepository.state.value.let {
        it is AuthState.Guest || it is AuthState.ProfileRequired
    }

    private fun requestSignIn() {
        showBillingMessage(R.string.pro_sign_in_required)
        startActivity(AccountActivity.intent(this))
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

    private fun onUi(block: () -> Unit) {
        runOnUiThread {
            if (!isFinishing && !isDestroyed) block()
        }
    }

    companion object {
        private const val STATE_YEARLY = "pro.yearly"
        private const val PAYMENT_TIMEOUT_MS = 10_000L

        /** Share of the width one plan card takes; the rest lets the next card peek in. */
        private const val CARD_WIDTH_SHARE = 0.82f
        private const val SNAP_DELAY_MS = 90L
        private const val SNAP_SLOP_PX = 2

        fun intent(context: Context): Intent = Intent(context, ProActivity::class.java)
    }
}

internal fun shouldShowPlanCard(current: SubscriptionTier, target: SubscriptionTier): Boolean =
    !current.includes(target)
