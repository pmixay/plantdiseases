package com.plantdiseases.app.ui.account

import android.app.Application
import android.content.Context
import android.os.Bundle
import android.view.LayoutInflater
import androidx.appcompat.view.ContextThemeWrapper
import androidx.core.view.isVisible
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.auth.InMemorySignupCompletionStore
import com.plantdiseases.app.auth.InstallationIdProvider
import com.plantdiseases.app.auth.NoOpLogoutRevocationStore
import com.plantdiseases.app.auth.PreparedRefresh
import com.plantdiseases.app.auth.RefreshTokenVault
import com.plantdiseases.app.data.account.AccountApiException
import com.plantdiseases.app.data.account.AuthProvider
import com.plantdiseases.app.databinding.ActivityEmailAuthBinding
import com.plantdiseases.app.testutil.FakeAccountApi
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class EmailAuthControllerTest {
    private val themedContext: Context
        get() = ContextThemeWrapper(
            ApplicationProvider.getApplicationContext(),
            R.style.Theme_PlantDiseases,
        )

    @Test
    fun signInRejectsShortPasswordAndClearsInput() = runTest {
        val api = FakeAccountApi()
        val binding = inflateBinding()
        createController(binding, api)

        binding.etSignInEmail.setText("gardener@example.com")
        binding.etSignInPassword.setText("short7!")
        binding.btnSignInSubmit.performClick()

        assertThat(binding.etSignInPassword.text?.toString()).isEmpty()
        assertThat(binding.tilSignInPassword.error?.toString())
            .isEqualTo(themedContext.getString(R.string.account_password_invalid))
        assertThat(api.emailLoginCalls).isEqualTo(0)
    }

    @Test
    fun signInAcceptsEightCharacterPassword() = runTest {
        val api = FakeAccountApi()
        val repository = newRepository(api)
        val binding = inflateBinding()
        createController(binding, api, repository)

        binding.etSignInEmail.setText("gardener@example.com")
        binding.etSignInPassword.setText("fern8!px")
        binding.btnSignInSubmit.performClick()

        assertThat(api.emailLoginCalls).isEqualTo(1)
        assertThat(repository.state.value).isInstanceOf(AuthState.Authenticated::class.java)
    }

    @Test
    fun signInAuthenticatesAndFinishes() = runTest {
        val api = FakeAccountApi()
        val repository = newRepository(api)
        val binding = inflateBinding()
        var finished: Pair<Boolean, Boolean>? = null
        createController(
            binding = binding,
            api = api,
            repository = repository,
            onFinished = { completed, authenticated -> finished = completed to authenticated },
        )

        binding.etSignInEmail.setText("gardener@example.com")
        binding.etSignInPassword.setText("correct horse garden staple")
        binding.btnSignInSubmit.performClick()

        assertThat(api.emailLoginCalls).isEqualTo(1)
        assertThat(api.lastEmail).isEqualTo("gardener@example.com")
        assertThat(binding.etSignInPassword.text?.toString()).isEmpty()
        assertThat(repository.state.value).isInstanceOf(AuthState.Authenticated::class.java)
        assertThat(finished).isEqualTo(true to true)
    }

    @Test
    fun signUpSendsCodeThenVerifiesIntoProfileRequired() = runTest {
        val api = FakeAccountApi()
        val repository = newRepository(api)
        val binding = inflateBinding()
        var finished: Pair<Boolean, Boolean>? = null
        val controller = createController(
            binding = binding,
            api = api,
            repository = repository,
            onFinished = { completed, authenticated -> finished = completed to authenticated },
        )

        assertThat(binding.authModeTabs.isVisible).isTrue()
        assertThat(binding.tabSignIn.isSelected).isTrue()
        assertThat(binding.tabSignUp.isSelected).isFalse()

        binding.etSignInEmail.setText("new@example.com")
        binding.tabSignUp.performClick()
        assertThat(controller.currentStep).isEqualTo(EmailAuthController.Step.SIGN_UP)
        assertThat(binding.authModeTabs.isVisible).isTrue()
        assertThat(binding.tabSignIn.isSelected).isFalse()
        assertThat(binding.tabSignUp.isSelected).isTrue()
        assertThat(binding.etSignUpEmail.text?.toString()).isEqualTo("new@example.com")

        binding.etSignUpPassword.setText("correct horse garden staple")
        binding.etSignUpPasswordConfirm.setText("mismatched garden passphrase")
        binding.btnSignUpSubmit.performClick()
        assertThat(binding.tilSignUpPasswordConfirm.error?.toString())
            .isEqualTo(themedContext.getString(R.string.email_auth_passwords_do_not_match))
        assertThat(api.emailRegistrationCalls).isEqualTo(0)

        binding.etSignUpPassword.setText("correct horse garden staple")
        binding.etSignUpPasswordConfirm.setText("correct horse garden staple")
        assertThat(binding.tilSignUpPasswordConfirm.error).isNull()
        binding.btnSignUpSubmit.performClick()

        assertThat(api.emailRegistrationCalls).isEqualTo(1)
        assertThat(controller.currentStep).isEqualTo(EmailAuthController.Step.VERIFY_CODE)
        assertThat(binding.authModeTabs.isVisible).isFalse()
        assertThat(binding.groupVerifyCode.isVisible).isTrue()
        assertThat(binding.tvSubtitle.text.toString()).contains("new@example.com")
        assertThat(binding.btnCodeBack.isVisible).isTrue()

        binding.etCode.setText("12345")
        binding.btnCodeSubmit.performClick()
        assertThat(binding.tilCode.error?.toString())
            .isEqualTo(themedContext.getString(R.string.email_auth_code_invalid))
        assertThat(api.emailVerifyCalls).isEqualTo(0)

        binding.etCode.setText("123456")
        binding.btnCodeSubmit.performClick()

        assertThat(api.emailVerifyCalls).isEqualTo(1)
        assertThat(api.lastVerifyCode).isEqualTo("123456")
        val state = repository.state.value as AuthState.ProfileRequired
        assertThat(state.provider).isEqualTo(AuthProvider.EMAIL)
        assertThat(finished).isEqualTo(true to false)
    }

    @Test
    fun forgotPasswordRequestsCodeThenConfirmsAndReturnsToSignIn() = runTest {
        val api = FakeAccountApi()
        val binding = inflateBinding()
        val messages = mutableListOf<Int>()
        val controller = createController(
            binding = binding,
            api = api,
            onMessage = { messages += it },
        )

        binding.etSignInEmail.setText("reset@example.com")
        binding.btnForgotPassword.performClick()
        assertThat(controller.currentStep)
            .isEqualTo(EmailAuthController.Step.FORGOT_PASSWORD_REQUEST)
        assertThat(binding.etResetEmail.text?.toString()).isEqualTo("reset@example.com")

        binding.btnResetSend.performClick()
        assertThat(api.passwordResetRequestCalls).isEqualTo(1)
        assertThat(controller.currentStep)
            .isEqualTo(EmailAuthController.Step.FORGOT_PASSWORD_CONFIRM)
        assertThat(binding.groupResetConfirm.isVisible).isTrue()

        binding.etResetCode.setText("654321")
        binding.etResetPassword.setText("brand new garden passphrase")
        binding.etResetPasswordConfirm.setText("brand new garden passphrase")
        binding.btnResetConfirmSubmit.performClick()

        assertThat(api.passwordResetConfirmCalls).isEqualTo(1)
        assertThat(api.lastPasswordResetCode).isEqualTo("654321")
        assertThat(api.lastPasswordResetNewPassword).isEqualTo("brand new garden passphrase")
        assertThat(messages).containsExactly(R.string.email_auth_reset_done)
        assertThat(controller.currentStep).isEqualTo(EmailAuthController.Step.SIGN_IN)
        assertThat(binding.etSignInEmail.text?.toString()).isEqualTo("reset@example.com")
    }

    @Test
    fun addEmailSendsCodeAndConfirmsForSignedInYandexUser() = runTest {
        val api = FakeAccountApi()
        val repository = newRepository(api)
        repository.signIn(AuthProvider.YANDEX, "provider-proof")
        val binding = inflateBinding()
        val messages = mutableListOf<Int>()
        var finished: Pair<Boolean, Boolean>? = null
        val controller = createController(
            binding = binding,
            api = api,
            repository = repository,
            initialStep = EmailAuthController.Step.ADD_EMAIL,
            addEmailReauthToken = "reauth-link-email",
            onMessage = { messages += it },
            onFinished = { completed, authenticated -> finished = completed to authenticated },
        )

        assertThat(binding.groupAddEmail.isVisible).isTrue()
        binding.etAddEmail.setText("yandex-user@example.com")
        binding.etAddPassword.setText("correct horse garden staple")
        binding.etAddPasswordConfirm.setText("correct horse garden staple")
        binding.btnAddEmailSubmit.performClick()

        assertThat(api.addEmailCalls).isEqualTo(1)
        assertThat(api.lastAddEmailReauthToken).isEqualTo("reauth-link-email")
        assertThat(controller.currentStep).isEqualTo(EmailAuthController.Step.VERIFY_CODE)
        assertThat(binding.btnCodeBack.isVisible).isFalse()

        binding.etCode.setText("778899")
        binding.btnCodeSubmit.performClick()

        assertThat(api.confirmAddEmailCalls).isEqualTo(1)
        assertThat(api.lastAddEmailCode).isEqualTo("778899")
        assertThat(messages).containsExactly(R.string.email_auth_add_done)
        assertThat(finished).isEqualTo(true to false)
    }

    @Test
    fun serverErrorShowsInlineBannerWithoutLeavingStep() = runTest {
        val api = FakeAccountApi().apply {
            emailLoginFailure = AccountApiException(401, "invalid_credentials")
        }
        val binding = inflateBinding()
        val controller = createController(binding, api)

        binding.etSignInEmail.setText("gardener@example.com")
        binding.etSignInPassword.setText("correct horse garden staple")
        binding.btnSignInSubmit.performClick()

        assertThat(controller.currentStep).isEqualTo(EmailAuthController.Step.SIGN_IN)
        assertThat(binding.tvError.isVisible).isTrue()
        assertThat(binding.tvError.text.toString())
            .isEqualTo(themedContext.getString(R.string.account_error_email_credentials))

        binding.etSignInPassword.setText("n")
        assertThat(binding.tvError.isVisible).isFalse()
    }

    @Test
    fun backNavigationWalksStepsAndSaveRestorePreservesVerificationStep() = runTest {
        val api = FakeAccountApi()
        val binding = inflateBinding()
        val controller = createController(binding, api)

        binding.tabSignUp.performClick()
        assertThat(controller.handleBack()).isTrue()
        assertThat(controller.currentStep).isEqualTo(EmailAuthController.Step.SIGN_IN)
        assertThat(controller.handleBack()).isFalse()

        binding.tabSignUp.performClick()
        binding.etSignUpEmail.setText("restore@example.com")
        binding.tabSignIn.performClick()
        assertThat(controller.currentStep).isEqualTo(EmailAuthController.Step.SIGN_IN)
        assertThat(binding.etSignInEmail.text?.toString()).isEqualTo("restore@example.com")

        binding.tabSignUp.performClick()
        binding.etSignUpPassword.setText("correct horse garden staple")
        binding.etSignUpPasswordConfirm.setText("correct horse garden staple")
        binding.btnSignUpSubmit.performClick()

        val saved = Bundle()
        controller.saveState(saved)

        val restoredBinding = inflateBinding()
        val restored = createController(restoredBinding, api)
        restored.restoreState(saved)

        assertThat(restored.currentStep).isEqualTo(EmailAuthController.Step.VERIFY_CODE)
        assertThat(restoredBinding.tvSubtitle.text.toString()).contains("restore@example.com")
        assertThat(restored.handleBack()).isTrue()
        assertThat(restored.currentStep).isEqualTo(EmailAuthController.Step.SIGN_UP)
    }

    @Test
    fun addEmailAsksForConfirmationAtTheButtonThenSendsTheCode() = runTest {
        val api = FakeAccountApi()
        val repository = newRepository(api)
        repository.signIn(AuthProvider.YANDEX, "provider-proof")
        val binding = inflateBinding()
        var asked = 0
        val controller = createController(
            binding = binding,
            api = api,
            repository = repository,
            initialStep = EmailAuthController.Step.ADD_EMAIL,
            onReauthNeeded = { asked++ },
        )

        binding.etAddEmail.setText("yandex-user@example.com")
        binding.etAddPassword.setText("correct horse garden staple")
        binding.etAddPasswordConfirm.setText("correct horse garden staple")
        binding.btnAddEmailSubmit.performClick()

        // The form was open first; only now is the user sent to confirm.
        assertThat(asked).isEqualTo(1)
        assertThat(api.addEmailCalls).isEqualTo(0)
        assertThat(controller.currentStep).isEqualTo(EmailAuthController.Step.ADD_EMAIL)

        controller.onReauthResult("fresh-token")

        assertThat(api.addEmailCalls).isEqualTo(1)
        assertThat(api.lastAddEmailReauthToken).isEqualTo("fresh-token")
        assertThat(controller.currentStep).isEqualTo(EmailAuthController.Step.VERIFY_CODE)
    }

    @Test
    fun addEmailStaysOnTheFormWhenTheConfirmationIsCancelled() = runTest {
        val api = FakeAccountApi()
        val repository = newRepository(api)
        repository.signIn(AuthProvider.YANDEX, "provider-proof")
        val binding = inflateBinding()
        val controller = createController(
            binding = binding,
            api = api,
            repository = repository,
            initialStep = EmailAuthController.Step.ADD_EMAIL,
            onReauthNeeded = {},
        )

        binding.etAddEmail.setText("yandex-user@example.com")
        binding.etAddPassword.setText("correct horse garden staple")
        binding.etAddPasswordConfirm.setText("correct horse garden staple")
        binding.btnAddEmailSubmit.performClick()
        controller.onReauthResult(null)

        assertThat(api.addEmailCalls).isEqualTo(0)
        assertThat(controller.currentStep).isEqualTo(EmailAuthController.Step.ADD_EMAIL)
        assertThat(binding.etAddEmail.text?.toString()).isEqualTo("yandex-user@example.com")
        assertThat(binding.etAddPassword.text?.toString()).isEqualTo("correct horse garden staple")
    }

    private fun inflateBinding(): ActivityEmailAuthBinding =
        ActivityEmailAuthBinding.inflate(LayoutInflater.from(themedContext))

    private fun TestScope.createController(
        binding: ActivityEmailAuthBinding,
        api: FakeAccountApi,
        repository: AuthRepository = newRepository(api),
        initialStep: EmailAuthController.Step = EmailAuthController.Step.SIGN_IN,
        addEmailReauthToken: String? = null,
        onMessage: (Int) -> Unit = {},
        onFinished: (Boolean, Boolean) -> Unit = { _, _ -> },
        onReauthNeeded: (() -> Unit)? = null,
    ): EmailAuthController = EmailAuthController(
        binding = binding,
        context = themedContext,
        scope = TestScope(UnconfinedTestDispatcher(testScheduler)),
        authRepository = repository,
        initialStep = initialStep,
        addEmailReauthToken = addEmailReauthToken,
        onMessage = onMessage,
        onFinished = onFinished,
        onReauthNeeded = onReauthNeeded,
    )

    private fun newRepository(api: FakeAccountApi): AuthRepository = AuthRepository(
        api = api,
        vault = InMemoryVault(),
        installationId = FixedInstallationId,
        logoutRevocations = NoOpLogoutRevocationStore,
        signupCompletions = InMemorySignupCompletionStore(),
        accountUiEnabled = true,
    )

    private class InMemoryVault : RefreshTokenVault {
        private var token: String? = null

        override fun read(): String? = token

        override fun prepareRefresh(): PreparedRefresh? =
            token?.let { PreparedRefresh(it, "00000000-0000-4000-8000-000000000010") }

        override fun write(token: String) {
            this.token = token
        }

        override fun clear() {
            token = null
        }
    }

    private data object FixedInstallationId : InstallationIdProvider {
        override fun get(): String = FakeAccountApi.INSTALLATION_ID

        override fun rotate() = Unit
    }
}
