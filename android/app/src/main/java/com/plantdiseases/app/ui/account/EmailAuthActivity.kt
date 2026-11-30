package com.plantdiseases.app.ui.account

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.plantdiseases.app.BuildConfig
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.databinding.ActivityEmailAuthBinding
import com.plantdiseases.app.push.PushManager
import com.plantdiseases.app.util.LocaleHelper
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject

/**
 * Dedicated email authentication flow: sign-in, sign-up with verification code,
 * password reset, and adding email to an already signed-in account.
 */
@AndroidEntryPoint
class EmailAuthActivity : AppCompatActivity() {
    @Inject
    lateinit var authRepository: AuthRepository

    private lateinit var binding: ActivityEmailAuthBinding
    private lateinit var controller: EmailAuthController

    // Opens the account screen only to confirm the user with a method they
    // already have (Yandex ID, VK ID), and returns the one-time token.
    private val reauthLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult(),
    ) { result ->
        if (!::controller.isInitialized) return@registerForActivityResult
        val token = result.data
            ?.getStringExtra(AccountActivity.EXTRA_REAUTH_TOKEN)
            ?.takeIf { result.resultCode == RESULT_OK }
        controller.onReauthResult(token)
    }

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!BuildConfig.ACCOUNT_UI_ENABLED || !BuildConfig.EMAIL_PASSWORD_AUTH_ENABLED) {
            finish()
            return
        }
        binding = ActivityEmailAuthBinding.inflate(layoutInflater)
        setContentView(binding.root)
        applyAccountWindowInsets(binding.root, binding.emailAuthColumn, binding.emailAuthScroll)

        val mode = intent.getStringExtra(EXTRA_MODE)
        val initialStep = if (mode == MODE_ADD_EMAIL) {
            EmailAuthController.Step.ADD_EMAIL
        } else {
            EmailAuthController.Step.SIGN_IN
        }
        val reauthToken = if (savedInstanceState == null) {
            intent.getStringExtra(EXTRA_REAUTH_TOKEN)
        } else {
            null
        }
        controller = EmailAuthController(
            binding = binding,
            context = this,
            scope = lifecycleScope,
            authRepository = authRepository,
            initialStep = initialStep,
            addEmailReauthToken = reauthToken,
            onMessage = { messageRes ->
                Toast.makeText(this, messageRes, Toast.LENGTH_LONG).show()
            },
            onFinished = { completed, authenticated ->
                if (authenticated) {
                    PushManager.registerIfEnabled(this)
                }
                if (completed) {
                    setResult(RESULT_OK)
                }
                finish()
            },
            onReauthNeeded = {
                reauthLauncher.launch(AccountActivity.linkEmailReauthIntent(this))
            },
        )
        controller.restoreState(savedInstanceState)

        binding.toolbar.setNavigationOnClickListener {
            if (!controller.handleBack()) finish()
        }
        onBackPressedDispatcher.addCallback(
            this,
            object : OnBackPressedCallback(true) {
                override fun handleOnBackPressed() {
                    if (!controller.handleBack()) finish()
                }
            },
        )
    }

    override fun onSaveInstanceState(outState: Bundle) {
        if (::controller.isInitialized) {
            controller.saveState(outState)
        }
        super.onSaveInstanceState(outState)
    }

    companion object {
        private const val EXTRA_MODE = "email_auth.mode"
        private const val EXTRA_REAUTH_TOKEN = "email_auth.reauth_token"
        private const val MODE_SIGN_IN = "sign_in"
        private const val MODE_ADD_EMAIL = "add_email"

        fun signInIntent(context: Context): Intent =
            Intent(context, EmailAuthActivity::class.java)
                .putExtra(EXTRA_MODE, MODE_SIGN_IN)

        /** Opens the form at once; the confirmation is asked for when the user continues. */
        fun addEmailIntent(context: Context, reauthToken: String? = null): Intent =
            Intent(context, EmailAuthActivity::class.java)
                .putExtra(EXTRA_MODE, MODE_ADD_EMAIL)
                .apply { reauthToken?.let { putExtra(EXTRA_REAUTH_TOKEN, it) } }
    }
}
