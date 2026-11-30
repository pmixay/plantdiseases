package com.plantdiseases.app.ui.account

import androidx.annotation.StringRes
import com.plantdiseases.app.R
import com.plantdiseases.app.data.account.AccountApiException
import java.io.IOException
import java.net.IDN

internal enum class EmailAuthenticationAction {
    SIGN_IN,
    REGISTER,
}

internal enum class EmailCredentialIssue {
    INVALID_EMAIL,
    INVALID_PASSWORD_LENGTH,
}

internal enum class EmailNewPasswordIssue {
    INVALID_LENGTH,
    MISMATCH,
}

internal enum class EmailAuthenticationError {
    CREDENTIALS,
    REGISTRATION,
    GENERIC,
}

internal enum class EmailAuthFlowAction {
    SIGN_IN,
    SIGN_UP,
    VERIFY_SIGN_UP,
    RESET_REQUEST,
    RESET_CONFIRM,
    ADD_EMAIL,
    ADD_EMAIL_CONFIRM,
}

internal fun validateEmailCredential(email: String, password: String): EmailCredentialIssue? {
    if (!emailAddressIsValid(email)) return EmailCredentialIssue.INVALID_EMAIL
    if (!passwordLengthIsValid(password)) return EmailCredentialIssue.INVALID_PASSWORD_LENGTH
    return null
}

internal fun validateNewPasswordPair(
    password: String,
    confirm: String,
): EmailNewPasswordIssue? {
    if (!passwordLengthIsValid(password)) return EmailNewPasswordIssue.INVALID_LENGTH
    if (password != confirm) return EmailNewPasswordIssue.MISMATCH
    return null
}

internal fun passwordLengthIsValid(password: String): Boolean =
    password.codePointCount(0, password.length) in PASSWORD_MIN_LENGTH..PASSWORD_MAX_LENGTH

internal fun verificationCodeIsValid(code: String): Boolean {
    val trimmed = code.trim()
    return trimmed.length == VERIFICATION_CODE_LENGTH && trimmed.all { it in '0'..'9' }
}

/** Mirrors the account service's public-address shape without normalizing or retaining the value. */
internal fun emailAddressIsValid(email: String): Boolean {
    val candidate = email.trim()
    if (candidate.count { it == '@' } != 1) return false
    val (local, rawDomain) = candidate.split('@', limit = 2)
    if (
        local.isEmpty() ||
        local.length > EMAIL_LOCAL_MAX_LENGTH ||
        local.startsWith('.') ||
        local.endsWith('.') ||
        ".." in local ||
        !EMAIL_LOCAL_PATTERN.matches(local)
    ) {
        return false
    }
    val domain = runCatching { IDN.toASCII(rawDomain.removeSuffix(".")) }.getOrNull()
        ?.lowercase()
        ?: return false
    val labels = domain.split('.')
    if (
        labels.size < 2 ||
        domain.length > EMAIL_DOMAIN_MAX_LENGTH ||
        labels.any { !EMAIL_DOMAIN_LABEL_PATTERN.matches(it) }
    ) {
        return false
    }
    return "$local@$domain".length <= EMAIL_MAX_LENGTH
}

internal fun emailAuthenticationError(
    action: EmailAuthenticationAction,
    serverCode: String?,
): EmailAuthenticationError = when {
    action == EmailAuthenticationAction.SIGN_IN && serverCode == "invalid_credentials" ->
        EmailAuthenticationError.CREDENTIALS
    action == EmailAuthenticationAction.REGISTER &&
        serverCode in setOf("invalid_registration", "registration_unavailable") ->
        EmailAuthenticationError.REGISTRATION
    else -> EmailAuthenticationError.GENERIC
}

@StringRes
internal fun emailAuthErrorMessage(
    failure: Throwable?,
    action: EmailAuthFlowAction,
): Int {
    if (failure is IOException) return R.string.account_error_retry_online
    val code = (failure as? AccountApiException)?.errorCode
    return when (code) {
        "rate_limited" -> R.string.email_auth_error_rate_limited
        "email_auth_unavailable" -> R.string.email_auth_error_unavailable
        "deletion_pending" -> R.string.email_auth_error_deletion_pending
        "identity_already_linked" -> R.string.account_error_identity_linked
        "reauth_required" -> R.string.email_auth_error_reauth_expired
        "invalid_code" -> R.string.email_auth_error_invalid_code
        "pending_signup_expired", "pending_signup_replayed" ->
            R.string.email_auth_error_code_expired
        "email_already_registered" -> R.string.email_auth_error_already_registered
        "invalid_password" -> R.string.account_password_invalid
        "invalid_email" -> R.string.account_email_invalid
        "invalid_credentials" -> if (action == EmailAuthFlowAction.SIGN_IN) {
            R.string.account_error_email_credentials
        } else {
            R.string.account_error_generic
        }
        "invalid_registration", "registration_unavailable" -> if (
            action == EmailAuthFlowAction.SIGN_UP || action == EmailAuthFlowAction.ADD_EMAIL
        ) {
            R.string.account_error_email_registration
        } else {
            R.string.account_error_generic
        }
        else -> R.string.account_error_generic
    }
}

private const val PASSWORD_MIN_LENGTH = 8
private const val PASSWORD_MAX_LENGTH = 128
private const val VERIFICATION_CODE_LENGTH = 6
private const val EMAIL_LOCAL_MAX_LENGTH = 64
private const val EMAIL_DOMAIN_MAX_LENGTH = 253
private const val EMAIL_MAX_LENGTH = 254
private val EMAIL_LOCAL_PATTERN = Regex("[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+")
private val EMAIL_DOMAIN_LABEL_PATTERN =
    Regex("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")
