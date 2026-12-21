package com.plantdiseases.app.ui.account

import android.content.Context
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.TextView
import androidx.annotation.StringRes
import androidx.core.content.ContextCompat
import androidx.core.view.isVisible
import androidx.core.widget.doAfterTextChanged
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.databinding.ActivityEmailAuthBinding
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/**
 * Coordinates the email authentication steps (sign-in, sign-up, verification code,
 * password reset, and adding email to an existing account) on [ActivityEmailAuthBinding].
 * Kept independent of Hilt so Robolectric tests can exercise every step directly.
 */
internal class EmailAuthController(
    private val binding: ActivityEmailAuthBinding,
    private val context: Context,
    private val scope: CoroutineScope,
    private val authRepository: AuthRepository,
    initialStep: Step = Step.SIGN_IN,
    private var addEmailReauthToken: String? = null,
    private val onMessage: (Int) -> Unit,
    private val onFinished: (completed: Boolean, authenticated: Boolean) -> Unit,
    /**
     * Adding an email needs a fresh confirmation from a method the account
     * already has. When there is no token yet, the form asks the host for one
     * at the moment the user presses the button, then continues by itself
     * through [onReauthResult].
     */
    private val onReauthNeeded: (() -> Unit)? = null,
) {
    enum class Step {
        SIGN_IN,
        SIGN_UP,
        VERIFY_CODE,
        FORGOT_PASSWORD_REQUEST,
        FORGOT_PASSWORD_CONFIRM,
        ADD_EMAIL,
    }

    enum class CodeMode {
        SIGN_UP,
        ADD_EMAIL,
    }

    var currentStep: Step = initialStep
        private set

    private var codeMode: CodeMode = if (initialStep == Step.ADD_EMAIL) {
        CodeMode.ADD_EMAIL
    } else {
        CodeMode.SIGN_UP
    }
    private var pendingEmail: String = ""

    /** Email and password typed before the confirmation hop. Memory only, never saved. */
    private var heldAddEmail: Pair<String, String>? = null
    private var pendingSignupToken: String? = null

    /** The token of the last reset request: the mailed code works only with it. */
    private var pendingResetToken: String? = null
    private var codeExpiresMinutes: Int = DEFAULT_CODE_EXPIRY_MINUTES
    private var loading: Boolean = false

    init {
        bindListeners()
        renderStep()
    }

    fun restoreState(savedInstanceState: Bundle?) {
        if (savedInstanceState == null) return
        savedInstanceState.getString(STATE_STEP)
            ?.let { stored -> Step.entries.firstOrNull { it.name == stored } }
            ?.let { currentStep = it }
        savedInstanceState.getString(STATE_CODE_MODE)
            ?.let { stored -> CodeMode.entries.firstOrNull { it.name == stored } }
            ?.let { codeMode = it }
        pendingEmail = savedInstanceState.getString(STATE_PENDING_EMAIL).orEmpty()
        pendingSignupToken = savedInstanceState.getString(STATE_PENDING_SIGNUP_TOKEN)
        pendingResetToken = savedInstanceState.getString(STATE_PENDING_RESET_TOKEN)
        codeExpiresMinutes = savedInstanceState.getInt(
            STATE_CODE_EXPIRES_MINUTES,
            DEFAULT_CODE_EXPIRY_MINUTES,
        )
        renderStep()
    }

    fun saveState(outState: Bundle) {
        outState.putString(STATE_STEP, currentStep.name)
        outState.putString(STATE_CODE_MODE, codeMode.name)
        outState.putString(STATE_PENDING_EMAIL, pendingEmail)
        pendingSignupToken?.let { outState.putString(STATE_PENDING_SIGNUP_TOKEN, it) }
        pendingResetToken?.let { outState.putString(STATE_PENDING_RESET_TOKEN, it) }
        outState.putInt(STATE_CODE_EXPIRES_MINUTES, codeExpiresMinutes)
    }

    /** Returns true if navigation stepped back within the email flow, false to close the screen. */
    fun handleBack(): Boolean {
        if (loading) return true
        return when (currentStep) {
            Step.SIGN_IN, Step.ADD_EMAIL -> false
            Step.SIGN_UP, Step.FORGOT_PASSWORD_REQUEST -> {
                showStep(Step.SIGN_IN)
                true
            }
            Step.FORGOT_PASSWORD_CONFIRM -> {
                showStep(Step.FORGOT_PASSWORD_REQUEST)
                true
            }
            Step.VERIFY_CODE -> if (codeMode == CodeMode.SIGN_UP) {
                showStep(Step.SIGN_UP)
                true
            } else {
                false
            }
        }
    }

    private fun bindListeners() {
        binding.tabSignIn.setOnClickListener {
            if (currentStep != Step.SIGN_IN) {
                val email = binding.etSignUpEmail.text?.toString()?.trim().orEmpty()
                if (email.isNotEmpty()) binding.etSignInEmail.setText(email)
                showStep(Step.SIGN_IN)
            }
        }
        binding.tabSignUp.setOnClickListener {
            if (currentStep != Step.SIGN_UP) {
                val email = binding.etSignInEmail.text?.toString()?.trim().orEmpty()
                if (email.isNotEmpty()) binding.etSignUpEmail.setText(email)
                showStep(Step.SIGN_UP)
            }
        }

        binding.btnSignInSubmit.setOnClickListener { submitSignIn() }
        binding.etSignInPassword.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_DONE) {
                submitSignIn()
                true
            } else {
                false
            }
        }
        binding.btnForgotPassword.setOnClickListener {
            val email = binding.etSignInEmail.text?.toString()?.trim().orEmpty()
            if (email.isNotEmpty()) binding.etResetEmail.setText(email)
            showStep(Step.FORGOT_PASSWORD_REQUEST)
        }

        binding.btnSignUpSubmit.setOnClickListener { submitSignUp() }
        binding.etSignUpPasswordConfirm.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_DONE) {
                submitSignUp()
                true
            } else {
                false
            }
        }

        binding.btnCodeSubmit.setOnClickListener { submitVerificationCode() }
        binding.etCode.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_DONE) {
                submitVerificationCode()
                true
            } else {
                false
            }
        }
        binding.btnCodeBack.setOnClickListener {
            if (codeMode == CodeMode.SIGN_UP) {
                showStep(Step.SIGN_UP)
            } else {
                onFinished(false, false)
            }
        }

        binding.btnResetSend.setOnClickListener { submitResetRequest() }
        binding.etResetEmail.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_DONE) {
                submitResetRequest()
                true
            } else {
                false
            }
        }
        binding.btnResetHaveCode.setOnClickListener { openResetConfirmWithTypedEmail() }

        binding.btnResetConfirmSubmit.setOnClickListener { submitResetConfirm() }
        binding.etResetPasswordConfirm.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_DONE) {
                submitResetConfirm()
                true
            } else {
                false
            }
        }
        binding.btnResetRequestAgain.setOnClickListener { showStep(Step.FORGOT_PASSWORD_REQUEST) }

        binding.btnAddEmailSubmit.setOnClickListener { submitAddEmail() }
        binding.etAddPasswordConfirm.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_DONE) {
                submitAddEmail()
                true
            } else {
                false
            }
        }

        bindErrorClearing()
    }

    private fun bindErrorClearing() {
        clearErrorOnEdit(binding.etSignInEmail, binding.tilSignInEmail)
        clearErrorOnEdit(binding.etSignInPassword, binding.tilSignInPassword)
        clearErrorOnEdit(binding.etSignUpEmail, binding.tilSignUpEmail)
        clearErrorOnEdit(binding.etSignUpPassword, binding.tilSignUpPassword)
        clearErrorOnEdit(binding.etSignUpPasswordConfirm, binding.tilSignUpPasswordConfirm)
        clearErrorOnEdit(binding.etCode, binding.tilCode)
        clearErrorOnEdit(binding.etResetEmail, binding.tilResetEmail)
        clearErrorOnEdit(binding.etResetCode, binding.tilResetCode)
        clearErrorOnEdit(binding.etResetPassword, binding.tilResetPassword)
        clearErrorOnEdit(binding.etResetPasswordConfirm, binding.tilResetPasswordConfirm)
        clearErrorOnEdit(binding.etAddEmail, binding.tilAddEmail)
        clearErrorOnEdit(binding.etAddPassword, binding.tilAddPassword)
        clearErrorOnEdit(binding.etAddPasswordConfirm, binding.tilAddPasswordConfirm)
    }

    private fun clearErrorOnEdit(input: TextInputEditText, layout: TextInputLayout) {
        input.doAfterTextChanged {
            if (layout.error != null) {
                layout.error = null
            }
            if (binding.tvError.isVisible) {
                binding.tvError.isVisible = false
                binding.tvError.text = ""
            }
        }
    }

    private fun showStep(step: Step) {
        clearPasswords()
        clearErrors()
        currentStep = step
        renderStep()
    }

    private fun renderStep() {
        val showModeTabs = currentStep == Step.SIGN_IN || currentStep == Step.SIGN_UP
        binding.authModeTabs.isVisible = showModeTabs
        if (showModeTabs) {
            styleModeTab(
                tab = binding.tabSignIn,
                label = binding.tvTabSignIn,
                active = currentStep == Step.SIGN_IN,
            )
            styleModeTab(
                tab = binding.tabSignUp,
                label = binding.tvTabSignUp,
                active = currentStep == Step.SIGN_UP,
            )
        }

        binding.groupSignIn.isVisible = currentStep == Step.SIGN_IN
        binding.groupSignUp.isVisible = currentStep == Step.SIGN_UP
        binding.groupVerifyCode.isVisible = currentStep == Step.VERIFY_CODE
        binding.groupResetRequest.isVisible = currentStep == Step.FORGOT_PASSWORD_REQUEST
        binding.groupResetConfirm.isVisible = currentStep == Step.FORGOT_PASSWORD_CONFIRM
        binding.groupAddEmail.isVisible = currentStep == Step.ADD_EMAIL

        binding.toolbar.setTitle(
            when (currentStep) {
                Step.SIGN_IN -> R.string.email_auth_sign_in_title
                Step.SIGN_UP -> R.string.email_auth_sign_up_title
                Step.VERIFY_CODE -> R.string.email_auth_verify_title
                Step.FORGOT_PASSWORD_REQUEST -> R.string.email_auth_reset_title
                Step.FORGOT_PASSWORD_CONFIRM -> R.string.email_auth_reset_confirm_title
                Step.ADD_EMAIL -> R.string.email_auth_add_title
            },
        )
        binding.tvSubtitle.text = when (currentStep) {
            Step.SIGN_IN -> context.getString(R.string.email_auth_sign_in_subtitle)
            Step.SIGN_UP -> context.getString(R.string.email_auth_sign_up_subtitle)
            Step.VERIFY_CODE -> context.getString(
                R.string.email_auth_verify_body,
                pendingEmail,
                codeExpiresMinutes,
            )
            Step.FORGOT_PASSWORD_REQUEST -> context.getString(R.string.email_auth_reset_subtitle)
            Step.FORGOT_PASSWORD_CONFIRM -> context.getString(
                R.string.email_auth_reset_confirm_body,
                pendingEmail,
                codeExpiresMinutes,
            )
            Step.ADD_EMAIL -> context.getString(R.string.email_auth_add_subtitle)
        }
        binding.btnCodeBack.isVisible = codeMode == CodeMode.SIGN_UP
    }

    private fun styleModeTab(tab: View, label: TextView, active: Boolean) {
        tab.isSelected = active
        tab.setBackgroundResource(if (active) R.drawable.bg_segment_active else 0)
        label.setTextColor(
            ContextCompat.getColor(
                context,
                if (active) R.color.on_primary else R.color.on_surface,
            ),
        )
    }

    private fun submitSignIn() {
        val email = binding.etSignInEmail.text?.toString()?.trim().orEmpty()
        val password = binding.etSignInPassword.text?.toString().orEmpty()
        binding.etSignInPassword.text?.clear()
        clearErrors()
        when (validateEmailCredential(email, password)) {
            EmailCredentialIssue.INVALID_EMAIL -> {
                binding.tilSignInEmail.error = context.getString(R.string.account_email_invalid)
                binding.etSignInEmail.requestFocus()
                return
            }
            EmailCredentialIssue.INVALID_PASSWORD_LENGTH -> {
                binding.tilSignInPassword.error =
                    context.getString(R.string.account_password_invalid)
                binding.etSignInPassword.requestFocus()
                return
            }
            null -> Unit
        }
        runRequest(EmailAuthFlowAction.SIGN_IN) {
            authRepository.signInWithEmail(email, password)
            val authenticated = authRepository.state.value is AuthState.Authenticated
            onFinished(true, authenticated)
        }
    }

    private fun submitSignUp() {
        val email = binding.etSignUpEmail.text?.toString()?.trim().orEmpty()
        val password = binding.etSignUpPassword.text?.toString().orEmpty()
        val confirm = binding.etSignUpPasswordConfirm.text?.toString().orEmpty()
        binding.etSignUpPassword.text?.clear()
        binding.etSignUpPasswordConfirm.text?.clear()
        clearErrors()
        if (!emailAddressIsValid(email)) {
            binding.tilSignUpEmail.error = context.getString(R.string.account_email_invalid)
            binding.etSignUpEmail.requestFocus()
            return
        }
        when (validateNewPasswordPair(password, confirm)) {
            EmailNewPasswordIssue.INVALID_LENGTH -> {
                binding.tilSignUpPassword.error =
                    context.getString(R.string.account_password_invalid)
                binding.etSignUpPassword.requestFocus()
                return
            }
            EmailNewPasswordIssue.MISMATCH -> {
                binding.tilSignUpPasswordConfirm.error =
                    context.getString(R.string.email_auth_passwords_do_not_match)
                binding.etSignUpPasswordConfirm.requestFocus()
                return
            }
            null -> Unit
        }
        runRequest(EmailAuthFlowAction.SIGN_UP) {
            val verification = authRepository.registerWithEmail(email, password)
            pendingEmail = email
            pendingSignupToken = verification.pendingSignupToken
            codeExpiresMinutes = expiresInMinutes(verification.expiresIn)
            codeMode = CodeMode.SIGN_UP
            binding.etCode.text?.clear()
            showStep(Step.VERIFY_CODE)
        }
    }

    private fun submitVerificationCode() {
        val code = binding.etCode.text?.toString()?.trim().orEmpty()
        clearErrors()
        if (!verificationCodeIsValid(code)) {
            binding.tilCode.error = context.getString(R.string.email_auth_code_invalid)
            binding.etCode.requestFocus()
            return
        }
        if (codeMode == CodeMode.SIGN_UP) {
            val token = pendingSignupToken
            if (token.isNullOrBlank()) {
                showBannerError(R.string.email_auth_error_code_expired)
                return
            }
            runRequest(EmailAuthFlowAction.VERIFY_SIGN_UP) {
                authRepository.verifyEmailSignup(token, code)
                pendingSignupToken = null
                onFinished(true, false)
            }
        } else {
            runRequest(EmailAuthFlowAction.ADD_EMAIL_CONFIRM) {
                authRepository.confirmAddEmail(code).getOrThrow()
                onMessage(R.string.email_auth_add_done)
                onFinished(true, false)
            }
        }
    }

    private fun submitResetRequest() {
        val email = binding.etResetEmail.text?.toString()?.trim().orEmpty()
        clearErrors()
        if (!emailAddressIsValid(email)) {
            binding.tilResetEmail.error = context.getString(R.string.account_email_invalid)
            binding.etResetEmail.requestFocus()
            return
        }
        runRequest(EmailAuthFlowAction.RESET_REQUEST) {
            val response = authRepository.requestPasswordReset(email)
            pendingEmail = email
            pendingResetToken = response.resetToken
            codeExpiresMinutes = expiresInMinutes(response.expiresIn)
            binding.etResetCode.text?.clear()
            showStep(Step.FORGOT_PASSWORD_CONFIRM)
        }
    }

    private fun openResetConfirmWithTypedEmail() {
        val email = binding.etResetEmail.text?.toString()?.trim().orEmpty()
        clearErrors()
        if (!emailAddressIsValid(email)) {
            binding.tilResetEmail.error = context.getString(R.string.account_email_invalid)
            binding.etResetEmail.requestFocus()
            return
        }
        // The code of the last request works only with its token, which stays for its address.
        if (!email.equals(pendingEmail, ignoreCase = true)) pendingResetToken = null
        pendingEmail = email
        codeExpiresMinutes = DEFAULT_CODE_EXPIRY_MINUTES
        binding.etResetCode.text?.clear()
        showStep(Step.FORGOT_PASSWORD_CONFIRM)
    }

    private fun submitResetConfirm() {
        val code = binding.etResetCode.text?.toString()?.trim().orEmpty()
        val password = binding.etResetPassword.text?.toString().orEmpty()
        val confirm = binding.etResetPasswordConfirm.text?.toString().orEmpty()
        binding.etResetPassword.text?.clear()
        binding.etResetPasswordConfirm.text?.clear()
        clearErrors()
        if (!verificationCodeIsValid(code)) {
            binding.tilResetCode.error = context.getString(R.string.email_auth_code_invalid)
            binding.etResetCode.requestFocus()
            return
        }
        when (validateNewPasswordPair(password, confirm)) {
            EmailNewPasswordIssue.INVALID_LENGTH -> {
                binding.tilResetPassword.error =
                    context.getString(R.string.account_password_invalid)
                binding.etResetPassword.requestFocus()
                return
            }
            EmailNewPasswordIssue.MISMATCH -> {
                binding.tilResetPasswordConfirm.error =
                    context.getString(R.string.email_auth_passwords_do_not_match)
                binding.etResetPasswordConfirm.requestFocus()
                return
            }
            null -> Unit
        }
        val email = pendingEmail.ifBlank { binding.etResetEmail.text?.toString()?.trim().orEmpty() }
        if (!emailAddressIsValid(email)) {
            showStep(Step.FORGOT_PASSWORD_REQUEST)
            binding.tilResetEmail.error = context.getString(R.string.account_email_invalid)
            return
        }
        runRequest(EmailAuthFlowAction.RESET_CONFIRM) {
            authRepository.confirmPasswordReset(email, code, password, pendingResetToken)
            pendingResetToken = null
            onMessage(R.string.email_auth_reset_done)
            binding.etSignInEmail.setText(email)
            showStep(Step.SIGN_IN)
        }
    }

    private fun submitAddEmail() {
        val email = binding.etAddEmail.text?.toString()?.trim().orEmpty()
        val password = binding.etAddPassword.text?.toString().orEmpty()
        val confirm = binding.etAddPasswordConfirm.text?.toString().orEmpty()
        binding.etAddPassword.text?.clear()
        binding.etAddPasswordConfirm.text?.clear()
        clearErrors()
        if (!emailAddressIsValid(email)) {
            binding.tilAddEmail.error = context.getString(R.string.account_email_invalid)
            binding.etAddEmail.requestFocus()
            return
        }
        when (validateNewPasswordPair(password, confirm)) {
            EmailNewPasswordIssue.INVALID_LENGTH -> {
                binding.tilAddPassword.error =
                    context.getString(R.string.account_password_invalid)
                binding.etAddPassword.requestFocus()
                return
            }
            EmailNewPasswordIssue.MISMATCH -> {
                binding.tilAddPasswordConfirm.error =
                    context.getString(R.string.email_auth_passwords_do_not_match)
                binding.etAddPasswordConfirm.requestFocus()
                return
            }
            null -> Unit
        }
        val token = addEmailReauthToken
        if (token.isNullOrBlank()) {
            val askForConfirmation = onReauthNeeded
            if (askForConfirmation == null) {
                showBannerError(R.string.email_auth_error_reauth_expired)
            } else {
                // The fields were just cleared; keep what was typed in memory
                // only, for the confirmation hop, so the user does not retype it.
                heldAddEmail = email to password
                askForConfirmation()
            }
            return
        }
        sendAddEmail(email, password, token)
    }

    private fun sendAddEmail(email: String, password: String, token: String) {
        runRequest(EmailAuthFlowAction.ADD_EMAIL) {
            // A confirmation is good for one attempt: whatever the outcome, the
            // next press asks for a fresh one.
            val response = authRepository.addEmail(email, password, token)
                .also { addEmailReauthToken = null }
                .getOrThrow()
            addEmailReauthToken = null
            pendingEmail = email
            codeExpiresMinutes = expiresInMinutes(response.expiresIn)
            codeMode = CodeMode.ADD_EMAIL
            binding.etCode.text?.clear()
            showStep(Step.VERIFY_CODE)
        }
    }

    /** The host's answer to [onReauthNeeded]: a fresh token, or null when it was cancelled. */
    fun onReauthResult(token: String?) {
        val held = heldAddEmail
        heldAddEmail = null
        if (currentStep != Step.ADD_EMAIL) return
        if (token.isNullOrBlank()) {
            // Put the password back so a second try is one press away.
            held?.let { (_, password) ->
                binding.etAddPassword.setText(password)
                binding.etAddPasswordConfirm.setText(password)
            }
            showBannerError(R.string.email_auth_error_reauth_cancelled)
            return
        }
        if (held == null) {
            // The form was recreated while confirming: keep the token, the user
            // retypes the password and the next press goes straight through.
            addEmailReauthToken = token
            return
        }
        sendAddEmail(held.first, held.second, token)
    }

    private fun runRequest(
        action: EmailAuthFlowAction,
        block: suspend () -> Unit,
    ) {
        if (loading) return
        setLoading(true)
        scope.launch {
            try {
                block()
            } catch (failure: CancellationException) {
                throw failure
            } catch (failure: Exception) {
                showBannerError(emailAuthErrorMessage(failure, action))
            } finally {
                setLoading(false)
            }
        }
    }

    private fun setLoading(active: Boolean) {
        loading = active
        binding.progress.isVisible = active
        setEnabledRecursively(binding.emailAuthContent, !active)
    }

    private fun setEnabledRecursively(view: View, enabled: Boolean) {
        view.isEnabled = enabled
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                setEnabledRecursively(view.getChildAt(index), enabled)
            }
        }
    }

    private fun clearPasswords() {
        binding.etSignInPassword.text?.clear()
        binding.etSignUpPassword.text?.clear()
        binding.etSignUpPasswordConfirm.text?.clear()
        binding.etResetPassword.text?.clear()
        binding.etResetPasswordConfirm.text?.clear()
        binding.etAddPassword.text?.clear()
        binding.etAddPasswordConfirm.text?.clear()
    }

    private fun clearErrors() {
        binding.tvError.isVisible = false
        binding.tvError.text = ""
        binding.tilSignInEmail.error = null
        binding.tilSignInPassword.error = null
        binding.tilSignUpEmail.error = null
        binding.tilSignUpPassword.error = null
        binding.tilSignUpPasswordConfirm.error = null
        binding.tilCode.error = null
        binding.tilResetEmail.error = null
        binding.tilResetCode.error = null
        binding.tilResetPassword.error = null
        binding.tilResetPasswordConfirm.error = null
        binding.tilAddEmail.error = null
        binding.tilAddPassword.error = null
        binding.tilAddPasswordConfirm.error = null
    }

    private fun showBannerError(@StringRes messageRes: Int) {
        binding.tvError.setText(messageRes)
        binding.tvError.isVisible = true
        binding.emailAuthScroll.scrollTo(0, 0)
    }

    private fun expiresInMinutes(expiresInSeconds: Int): Int =
        ((expiresInSeconds + SECONDS_PER_MINUTE - 1) / SECONDS_PER_MINUTE).coerceAtLeast(1)

    companion object {
        private const val DEFAULT_CODE_EXPIRY_MINUTES = 15
        private const val SECONDS_PER_MINUTE = 60
        private const val STATE_STEP = "email_auth.step"
        private const val STATE_CODE_MODE = "email_auth.code_mode"
        private const val STATE_PENDING_EMAIL = "email_auth.pending_email"
        private const val STATE_PENDING_SIGNUP_TOKEN = "email_auth.pending_signup_token"
        private const val STATE_PENDING_RESET_TOKEN = "email_auth.pending_reset_token"
        private const val STATE_CODE_EXPIRES_MINUTES = "email_auth.code_expires_minutes"
    }
}
