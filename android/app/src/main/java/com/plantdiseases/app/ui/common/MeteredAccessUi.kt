package com.plantdiseases.app.ui.common

import android.content.Context
import android.view.LayoutInflater
import android.widget.ImageView
import android.widget.TextView
import androidx.annotation.DrawableRes
import androidx.annotation.StringRes
import androidx.appcompat.app.AlertDialog
import androidx.core.view.isVisible
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.plantdiseases.app.R
import com.plantdiseases.app.billing.ProUi
import com.plantdiseases.app.data.repository.MeteredFeature
import com.plantdiseases.app.data.repository.ProRequiredException
import com.plantdiseases.app.data.repository.QuotaExhaustedException
import com.plantdiseases.app.ui.account.AccountActivity
import com.plantdiseases.app.ui.pro.ProActivity
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

/**
 * Shared, bilingual dialog for server-enforced feature budgets: the feature's
 * icon, a title naming the allowance that ran out (Gamma or Frontier scans,
 * identifications, AI Plant Doctor questions, care plans, live scans), one line on what
 * still works and when the allowance comes back ("Resets in 5 h 12 min, at
 * 03:00"). It never shows a "0 left" count. Guests are told that signing in
 * gives more, and while plans are offered they get "Sign in" beside "See plans".
 * It offers plans only while [ProUi.ENABLED]; otherwise the wording is plan-neutral.
 */
object MeteredAccessUi {
    fun handles(error: Throwable): Boolean = meteredDialogPolicy(error) != null

    @StringRes
    fun title(error: Throwable): Int =
        meteredDialogPolicy(error)?.title ?: R.string.metered_quota_title

    @StringRes
    fun message(error: Throwable): Int =
        meteredDialogPolicy(error)?.message ?: R.string.unknown_error

    /** The dialog body: the feature line, plus the sign-in hint for guests. */
    fun body(context: Context, error: Throwable): String {
        val policy = meteredDialogPolicy(error) ?: return context.getString(R.string.unknown_error)
        val main = context.getString(policy.message)
        return policy.hint?.let { "$main ${context.getString(it)}" } ?: main
    }

    /** Returns false for unrelated failures so callers can keep existing UX. */
    fun showDialog(context: Context, error: Throwable): Boolean {
        val dialog = createDialog(context, error) ?: return false
        dialog.show()
        return true
    }

    /** For hosts that need to dismiss the window on pause or configuration change. */
    internal fun createDialog(context: Context, error: Throwable): AlertDialog? {
        val policy = meteredDialogPolicy(error) ?: return null
        val view = LayoutInflater.from(context).inflate(R.layout.dialog_metered_limit, null)
        view.findViewById<ImageView>(R.id.iv_metered_icon).setImageResource(policy.icon)
        view.findViewById<TextView>(R.id.tv_metered_title).setText(policy.title)
        view.findViewById<TextView>(R.id.tv_metered_body).text = body(context, error)
        val reset = policy.resetAt?.let {
            formatMeteredResetLine(context, it, Instant.now(), ZoneId.systemDefault())
        }
        view.findViewById<TextView>(R.id.tv_metered_reset).text = reset
        view.findViewById<android.view.View>(R.id.metered_reset_row).isVisible = reset != null
        val builder = MaterialAlertDialogBuilder(context).setView(view)
        if (policy.offerPro) {
            builder
                .setPositiveButton(R.string.metered_view_pro) { _, _ ->
                    context.startActivity(ProActivity.intent(context))
                }
                .setNegativeButton(R.string.metered_not_now, null)
        } else {
            // An active PRO user has no higher plan to buy. A standard OK
            // action is truthful and remains localized/accessibility-friendly.
            builder.setPositiveButton(android.R.string.ok, null)
        }
        // A guest is offered sign-in beside the plans, not instead of them.
        if (policy.offerSignIn) {
            builder.setNeutralButton(R.string.metered_sign_in) { _, _ ->
                context.startActivity(AccountActivity.intent(context))
            }
        }
        return builder.create()
    }
}

/** The request was made without an account, so signing in may bring another allowance. */
internal fun Throwable.refusedAGuest(): Boolean =
    (this is QuotaExhaustedException && guest) || (this is ProRequiredException && guest)

internal data class MeteredDialogPolicy(
    @StringRes val title: Int,
    @StringRes val message: Int,
    val offerPro: Boolean,
    val remaining: Int?,
    val resetAt: String?,
    @DrawableRes val icon: Int = R.drawable.ic_clock,
    // The option has no allowance without an account: offer signing in.
    val offerSignIn: Boolean = false,
    // A second line after [message] (guests: signing in gives more).
    @StringRes val hint: Int? = null,
)

/** Title, body and icon naming the allowance that ran out. */
private data class FeatureLimitCopy(
    @StringRes val title: Int,
    @StringRes val body: Int,
    @DrawableRes val icon: Int,
)

private fun MeteredFeature.limitCopy(): FeatureLimitCopy = when (this) {
    MeteredFeature.ANALYSIS -> FeatureLimitCopy(
        R.string.metered_quota_title_analysis,
        R.string.metered_quota_body_analysis,
        R.drawable.ic_scan,
    )
    MeteredFeature.FRONTIER_ANALYSIS -> FeatureLimitCopy(
        R.string.metered_quota_title_frontier,
        R.string.metered_quota_body_frontier,
        R.drawable.ic_sparkle,
    )
    MeteredFeature.IDENTIFICATION -> FeatureLimitCopy(
        R.string.metered_quota_title_identify,
        R.string.metered_quota_body_identify,
        R.drawable.ic_search,
    )
    MeteredFeature.CHAT -> FeatureLimitCopy(
        R.string.metered_quota_title_chat,
        R.string.metered_quota_body_chat,
        R.drawable.ic_doctor_chat,
    )
    MeteredFeature.CARE_PLAN -> FeatureLimitCopy(
        R.string.metered_quota_title_care_plan,
        R.string.metered_quota_body_care_plan,
        R.drawable.ic_care,
    )
    MeteredFeature.LIVE_SCAN -> FeatureLimitCopy(
        R.string.metered_quota_title_live_scan,
        R.string.metered_quota_body_live_scan,
        R.drawable.ic_live_scan,
    )
    MeteredFeature.OTHER -> FeatureLimitCopy(
        R.string.metered_quota_title,
        R.string.metered_quota_body,
        R.drawable.ic_clock,
    )
}

internal fun meteredDialogPolicy(
    error: Throwable,
    proOffered: Boolean = ProUi.ENABLED,
): MeteredDialogPolicy? = when {
    proOffered -> proMeteredDialogPolicy(error)
    error is ProRequiredException ->
        // A zero allowance: today that is a guest asking for an account-only option.
        MeteredDialogPolicy(
            title = if (error.feature == MeteredFeature.FRONTIER_ANALYSIS) {
                R.string.metered_unavailable_title_frontier
            } else {
                R.string.metered_pro_active_unavailable_title
            },
            message = R.string.metered_unavailable_body,
            offerPro = false,
            remaining = error.remaining?.takeIf { it >= 0 },
            // A zero allowance has nothing to wait for: no reset line.
            resetAt = null,
            icon = R.drawable.ic_lock,
            offerSignIn = true,
        )
    error is QuotaExhaustedException -> {
        val copy = error.feature.limitCopy()
        MeteredDialogPolicy(
            title = copy.title,
            message = copy.body,
            offerPro = false,
            remaining = error.remaining.takeIf { it >= 0 },
            resetAt = error.resetAt.trim().takeIf(String::isNotEmpty),
            icon = copy.icon,
            offerSignIn = error.guest,
            hint = R.string.metered_quota_guest_hint.takeIf { error.guest },
        )
    }
    else -> null
}

private fun proMeteredDialogPolicy(error: Throwable): MeteredDialogPolicy? = when (error) {
    is ProRequiredException -> {
        val proPlan = error.plan.isProPlan()
        MeteredDialogPolicy(
            title = if (proPlan) {
                R.string.metered_pro_active_unavailable_title
            } else {
                R.string.metered_pro_required_title
            },
            message = if (proPlan) {
                R.string.metered_pro_required_active_body
            } else {
                R.string.metered_pro_required_body
            },
            offerPro = !proPlan,
            remaining = error.remaining?.takeIf { it >= 0 },
            resetAt = error.resetAt?.trim()?.takeIf(String::isNotEmpty),
            offerSignIn = error.guest,
        )
    }
    is QuotaExhaustedException -> {
        val proPlan = error.plan.isProPlan()
        val copy = error.feature.limitCopy()
        MeteredDialogPolicy(
            // The title and icon still name the allowance that ran out; the
            // body says what the plan can do about it.
            title = copy.title,
            icon = copy.icon,
            message = when {
                proPlan -> R.string.metered_quota_pro_body
                error.plan.isPlusPlan() -> R.string.metered_quota_plus_body
                else -> R.string.metered_quota_free_body
            },
            offerPro = !proPlan,
            remaining = error.remaining.takeIf { it >= 0 },
            resetAt = error.resetAt.trim().takeIf(String::isNotEmpty),
            offerSignIn = error.guest,
            hint = R.string.metered_quota_guest_hint.takeIf { error.guest },
        )
    }
    else -> null
}

internal fun formatMeteredResetAt(
    rawResetAt: String,
    locale: Locale,
    zoneId: ZoneId,
): String? {
    val instant = runCatching { Instant.parse(rawResetAt.trim()) }.getOrNull() ?: return null
    return runCatching {
        DateTimeFormatter
            .ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT)
            .withLocale(locale)
            .format(instant.atZone(zoneId))
    }.getOrNull()
}

/** "Resets in 5 h 12 min, at 03:00" for a server reset timestamp; null when
 *  the timestamp is unusable, so the dialog simply leaves the line out. */
internal fun formatMeteredResetLine(
    context: Context,
    rawResetAt: String,
    now: Instant,
    zoneId: ZoneId,
): String? {
    val reset = runCatching { Instant.parse(rawResetAt.trim()) }.getOrNull() ?: return null
    val minutes = Duration.between(now, reset).toMinutes().coerceAtLeast(0)
    val hours = (minutes / 60).toInt()
    val rest = (minutes % 60).toInt()
    val left = when {
        minutes < 1 -> context.getString(R.string.metered_duration_soon)
        hours == 0 -> context.getString(R.string.metered_duration_minutes, rest)
        rest == 0 -> context.getString(R.string.metered_duration_hours, hours)
        else -> context.getString(R.string.metered_duration_hours_minutes, hours, rest)
    }
    val locale = context.resources.configuration.locales[0]
    val at = DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(locale).format(reset.atZone(zoneId))
    return context.getString(R.string.metered_reset_in_at, left, at)
}

private fun String?.isProPlan(): Boolean = this?.trim().equals("pro", ignoreCase = true)

private fun String?.isPlusPlan(): Boolean = this?.trim().equals("plus", ignoreCase = true)
