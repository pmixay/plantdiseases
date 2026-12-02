package com.plantdiseases.app.ui.pro

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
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
import com.plantdiseases.app.billing.EntitlementState
import com.plantdiseases.app.billing.ProUi
import com.plantdiseases.app.billing.SubscriptionCatalog
import com.plantdiseases.app.billing.SubscriptionPeriod
import com.plantdiseases.app.data.account.AccountApi
import com.plantdiseases.app.data.account.AccountApiException
import com.plantdiseases.app.data.account.YooKassaCheckout
import com.plantdiseases.app.databinding.ActivityProBinding
import com.plantdiseases.app.ui.account.AccountActivity
import com.plantdiseases.app.util.LocaleHelper
import dagger.hilt.android.AndroidEntryPoint
import java.net.URI
import java.text.DateFormat
import java.time.Instant
import java.util.Date
import java.util.Locale
import java.util.UUID
import javax.inject.Inject
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

@AndroidEntryPoint
class ProActivity : AppCompatActivity() {
    @Inject
    lateinit var authRepository: AuthRepository

    @Inject
    lateinit var entitlementRepository: EntitlementRepository

    @Inject
    lateinit var accountApi: AccountApi

    private lateinit var binding: ActivityProBinding
    private var checkout: CheckoutAttempt? = null
    private var busy = false
    private var checkoutUnavailable = false

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!ProUi.PREVIEW_VISIBLE) {
            finish()
            return
        }
        binding = ActivityProBinding.inflate(layoutInflater)
        setContentView(binding.root)
        bindPricesAndActions()
        checkout = CheckoutAttempt.restore(savedInstanceState)
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                launch { entitlementRepository.state.collect { render() } }
                launch { authRepository.state.collect { render() } }
            }
        }
    }

    private fun bindPricesAndActions() {
        ViewCompat.setOnApplyWindowInsetsListener(binding.root) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            view.updatePadding(top = bars.top)
            binding.proScroll.updatePadding(bottom = bars.bottom)
            insets
        }
        val locale = Locale.forLanguageTag(LocaleHelper.getSavedLanguage(this))
        binding.tvMonthlyPrice.text = SubscriptionCatalog.price(SubscriptionPeriod.MONTH, locale)
        binding.tvYearlyPrice.text = SubscriptionCatalog.price(SubscriptionPeriod.YEAR, locale)
        binding.toolbar.setNavigationOnClickListener { finish() }
        binding.btnSignIn.setOnClickListener { startActivity(AccountActivity.intent(this)) }
        binding.btnMonthly.setOnClickListener { startCheckout(SubscriptionPeriod.MONTH) }
        binding.btnYearly.setOnClickListener { startCheckout(SubscriptionPeriod.YEAR) }
        binding.btnRefresh.setOnClickListener { refresh() }
        binding.btnManageSubscription.setOnClickListener {
            openExternal(
                "https://www.rustore.ru/help/users/purchases-and-returns/subscription-management",
                R.string.pro_manage_unavailable,
            )
        }
    }

    override fun onResume() {
        super.onResume()
        if (!::binding.isInitialized) return
        val attempt = checkout
        if (attempt?.orderId != null && attempt.sessionId == sessionId()) {
            refresh()
        } else {
            entitlementRepository.refreshInBackground()
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        checkout?.save(outState)
    }

    private fun startCheckout(period: SubscriptionPeriod) {
        if (busy || checkoutUnavailable || EntitlementPolicy.isActivePro(entitlementRepository.state.value)) return
        val owner = sessionId() ?: return
        val prior = checkout?.takeIf { it.sessionId == owner }
        if (prior?.orderId != null && prior.period != period) {
            showMessage(R.string.pro_purchase_conflict)
            return
        }
        val current = prior?.takeIf { it.period == period }
            ?: CheckoutAttempt(owner, period, UUID.randomUUID().toString()).also { checkout = it }
        runAction {
            val result = withTimeoutOrNull(PAYMENT_TIMEOUT_MS) {
                authRepository.authenticatedCall(current.sessionId) { token ->
                    accountApi.startYooKassaCheckout(token, SubscriptionCatalog.PLAN, period.wireName, current.requestId)
                }
            }
            handleCheckout(current, result, openConfirmation = true)
        }
    }

    private fun refresh() {
        if (busy) return
        val owner = sessionId() ?: return
        val current = checkout
        val orderId = current?.orderId
        runAction {
            if (current?.sessionId == owner && orderId != null) {
                val result = withTimeoutOrNull(PAYMENT_TIMEOUT_MS) {
                    authRepository.authenticatedCall(owner) { token ->
                        accountApi.yooKassaCheckoutStatus(token, orderId)
                    }
                }
                handleCheckout(current, result, openConfirmation = false)
            } else {
                refreshAccess()
            }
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
            showCheckoutError(result?.exceptionOrNull(), openConfirmation)
            return
        }
        val orderId = checkoutOrderId(response.orderId)
        if (orderId == null || (attempt.orderId != null && attempt.orderId != orderId)) {
            showMessage(R.string.pro_purchase_failed)
            return
        }
        checkout = attempt.copy(orderId = orderId)
        when (response.status) {
            "pending", "waiting_for_capture" -> {
                showMessage(R.string.pro_purchase_pending)
                if (openConfirmation) {
                    checkoutConfirmationUrl(response.confirmationUrl)?.let {
                        openExternal(it, R.string.pro_purchase_failed)
                    }
                }
            }
            "canceled" -> {
                checkout = null
                showMessage(R.string.pro_purchase_canceled)
            }
            "succeeded" -> {
                // Only the account entitlements endpoint may grant access.
                if (refreshAccess()) checkout = null
            }
            else -> showMessage(R.string.pro_purchase_failed)
        }
    }

    private fun showCheckoutError(error: Throwable?, starting: Boolean) {
        val apiError = error as? AccountApiException
        when {
            apiError?.errorCode == "yookassa_unavailable" || (starting && apiError?.statusCode == 404) -> {
                checkoutUnavailable = true
                showMessage(R.string.pro_pay_unavailable)
            }
            apiError?.statusCode == 409 -> showMessage(R.string.pro_purchase_conflict)
            else -> showMessage(R.string.pro_purchase_failed)
        }
    }

    private suspend fun refreshAccess(): Boolean {
        val result = withTimeoutOrNull(PAYMENT_TIMEOUT_MS) { entitlementRepository.refresh() }
        val ok = result?.isSuccess == true
        showMessage(if (ok) R.string.pro_refresh_success else R.string.pro_verification_unavailable)
        return ok
    }

    private fun runAction(block: suspend () -> Unit) {
        busy = true
        render()
        lifecycleScope.launch {
            try {
                block()
            } finally {
                busy = false
                render()
            }
        }
    }

    private fun render() {
        val state = entitlementRepository.state.value
        val snapshot = EntitlementPolicy.snapshot(state)
        val active = EntitlementPolicy.isActivePro(state)
        val signedIn = sessionId() != null
        binding.tvPlanStatus.text = when {
            active && snapshot?.validUntil != null -> formatActiveUntil(snapshot.validUntil)
            active -> getString(R.string.pro_status_active)
            state is EntitlementState.Checking -> getString(R.string.pro_status_checking)
            state is EntitlementState.Unavailable -> getString(R.string.pro_status_unavailable)
            else -> getString(R.string.pro_status_free)
        }
        val canStart = signedIn && !busy && !active && !checkoutUnavailable
        binding.btnMonthly.isEnabled = canStart
        binding.btnYearly.isEnabled = canStart
        binding.btnSignIn.isVisible = !signedIn && authRepository.state.value !is AuthState.Restoring
        binding.btnRefresh.isEnabled = signedIn && !busy
        binding.btnManageSubscription.isVisible = active && snapshot?.autoRenewing == true
        binding.progress.isVisible = busy
    }

    private fun sessionId(): String? =
        (authRepository.state.value as? AuthState.Authenticated)?.session?.sessionId

    private fun formatActiveUntil(raw: String): String = runCatching {
        val formatted = DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date.from(Instant.parse(raw)))
        getString(R.string.pro_status_active_until, formatted)
    }.getOrDefault(getString(R.string.pro_status_active))

    private fun openExternal(url: String, error: Int) {
        try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
        } catch (_: ActivityNotFoundException) {
            showMessage(error)
        }
    }

    private fun showMessage(message: Int) {
        binding.tvBillingMessage.setText(message)
        binding.tvBillingMessage.isVisible = true
    }

    companion object {
        private const val PAYMENT_TIMEOUT_MS = 10_000L

        fun intent(context: Context): Intent = Intent(context, ProActivity::class.java)
    }
}

private data class CheckoutAttempt(
    val sessionId: String,
    val period: SubscriptionPeriod,
    val requestId: String,
    val orderId: String? = null,
) {
    fun save(bundle: Bundle) {
        bundle.putString("checkout_session", sessionId)
        bundle.putString("checkout_period", period.name)
        bundle.putString("checkout_request", requestId)
        bundle.putString("checkout_order", orderId)
    }

    companion object {
        fun restore(bundle: Bundle?): CheckoutAttempt? {
            val session = bundle?.getString("checkout_session") ?: return null
            val period = SubscriptionPeriod.entries.find { it.name == bundle.getString("checkout_period") }
                ?: return null
            val request = checkoutOrderId(bundle.getString("checkout_request")) ?: return null
            return CheckoutAttempt(session, period, request, checkoutOrderId(bundle.getString("checkout_order")))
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
