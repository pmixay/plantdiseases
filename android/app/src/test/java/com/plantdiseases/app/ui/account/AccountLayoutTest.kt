package com.plantdiseases.app.ui.account

import android.app.Application
import android.content.Context
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.TextView
import androidx.appcompat.view.ContextThemeWrapper
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.test.core.app.ApplicationProvider
import com.google.android.material.appbar.MaterialToolbar
import com.google.android.material.button.MaterialButton
import com.google.android.material.imageview.ShapeableImageView
import com.google.android.material.textfield.TextInputEditText
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class AccountLayoutTest {
    private val context: Context
        get() = ContextThemeWrapper(
            ApplicationProvider.getApplicationContext(),
            R.style.Theme_PlantDiseases,
        )

    @Test
    fun guestActionsAreWideAndPlaceEmailNextToYandex() {
        val root = LayoutInflater.from(context).inflate(R.layout.activity_account, null)
        val avatar = root.findViewById<ShapeableImageView>(R.id.iv_avatar)
        val yandex = root.findViewById<MaterialButton>(R.id.btn_yandex)
        val email = root.findViewById<MaterialButton>(R.id.btn_email_sign_in)
        val providerContainer = yandex.parent as ViewGroup

        assertThat(root.findViewById<FrameLayout>(R.id.avatar_picker)).isNotNull()
        assertThat(avatar.layoutParams.width).isEqualTo(112.dp())
        assertThat(avatar.layoutParams.height).isEqualTo(112.dp())
        assertThat(yandex.layoutParams.width).isEqualTo(ViewGroup.LayoutParams.MATCH_PARENT)
        assertThat(email.layoutParams.width).isEqualTo(ViewGroup.LayoutParams.MATCH_PARENT)
        assertThat(providerContainer.indexOfChild(email))
            .isEqualTo(providerContainer.indexOfChild(yandex) + 1)
        assertThat(root.findViewById<MaterialButton>(R.id.btn_vk).layoutParams.width)
            .isEqualTo(ViewGroup.LayoutParams.MATCH_PARENT)
        assertThat(root.findViewById<MaterialButton>(R.id.btn_link_email).layoutParams.width)
            .isEqualTo(ViewGroup.LayoutParams.MATCH_PARENT)
        assertThat(root.findViewById<MaterialButton>(R.id.btn_later).text.toString())
            .isEqualTo(context.getString(R.string.account_later))
        assertThat(context.getString(R.string.account_login_pitch).lowercase())
            .doesNotContain("session")
        assertThat(context.getString(R.string.account_login_pitch).lowercase())
            .doesNotContain("community")
    }

    @Test
    fun quickSignInSheetPlacesEmailNextToYandex() {
        val root = LayoutInflater.from(context).inflate(R.layout.sheet_quick_sign_in, null)
        val yandex = root.findViewById<MaterialButton>(R.id.btn_quick_yandex)
        val email = root.findViewById<MaterialButton>(R.id.btn_quick_email)
        val container = yandex.parent as ViewGroup

        assertThat(yandex.layoutParams.width).isEqualTo(ViewGroup.LayoutParams.MATCH_PARENT)
        assertThat(email.layoutParams.width).isEqualTo(ViewGroup.LayoutParams.MATCH_PARENT)
        assertThat(container.indexOfChild(email)).isEqualTo(container.indexOfChild(yandex) + 1)
        assertThat(email.text.toString())
            .isEqualTo(context.getString(R.string.account_email_sign_in))
    }

    @Test
    fun emailAuthLayoutDisablesPasswordStateSavingAndShowsEightCharacterHint() {
        val root = LayoutInflater.from(context).inflate(R.layout.activity_email_auth, null)

        val passwordFields = listOf(
            R.id.et_sign_in_password,
            R.id.et_sign_up_password,
            R.id.et_sign_up_password_confirm,
            R.id.et_reset_password,
            R.id.et_reset_password_confirm,
            R.id.et_add_password,
            R.id.et_add_password_confirm,
        )
        passwordFields.forEach { fieldId ->
            assertThat(root.findViewById<TextInputEditText>(fieldId).isSaveEnabled).isFalse()
        }
        assertThat(root.findViewById<MaterialToolbar>(R.id.toolbar).title.toString())
            .isEqualTo(context.getString(R.string.email_auth_sign_in_title))
        assertThat(root.findViewById<View>(R.id.email_auth_card)).isNotNull()
        assertThat(root.findViewById<View>(R.id.auth_mode_tabs).visibility).isEqualTo(View.VISIBLE)
        assertThat(root.findViewById<TextView>(R.id.tv_tab_sign_in).text.toString())
            .isEqualTo(context.getString(R.string.email_auth_tab_sign_in))
        assertThat(root.findViewById<TextView>(R.id.tv_tab_sign_up).text.toString())
            .isEqualTo(context.getString(R.string.email_auth_tab_sign_up))
        assertThat(root.findViewById<TextView>(R.id.tv_sign_up_password_hint).text.toString())
            .contains("8")
        assertThat(root.findViewById<TextView>(R.id.tv_reset_password_hint).text.toString())
            .contains("8")
        assertThat(root.findViewById<TextView>(R.id.tv_add_password_hint).text.toString())
            .contains("8")
    }

    @Test
    fun toolbarColumnClearsTheStatusBarAndScrollClearsTheNavigationBar() {
        val root = LayoutInflater.from(context).inflate(R.layout.activity_account, null)
        val column = root.findViewById<View>(R.id.account_column)
        val scroll = root.findViewById<View>(R.id.account_scroll)
        val columnTop = column.paddingTop
        val scrollBottom = scroll.paddingBottom
        applyAccountWindowInsets(root, column, scroll)

        val bars = WindowInsetsCompat.Builder()
            .setInsets(WindowInsetsCompat.Type.systemBars(), Insets.of(0, 63, 0, 42))
            .build()
        ViewCompat.dispatchApplyWindowInsets(root, bars)

        assertThat(column.paddingTop).isEqualTo(columnTop + 63)
        assertThat(scroll.paddingBottom).isEqualTo(scrollBottom + 42)
    }

    private fun Int.dp(): Int = (this * context.resources.displayMetrics.density).toInt()
}
