package com.plantdiseases.app.design

import android.app.Application
import android.util.TypedValue
import androidx.appcompat.R as AppCompatR
import androidx.appcompat.view.ContextThemeWrapper
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Every dropdown and overflow menu takes its look from the app theme, so no
 * call site styles a popup by hand: the theme must resolve the popup
 * attributes to the app's own styles.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class PopupMenuStyleTest {

    private fun resolve(attr: Int): Int {
        val context = ContextThemeWrapper(
            ApplicationProvider.getApplicationContext<Application>(),
            R.style.Theme_PlantDiseases,
        )
        val value = TypedValue()
        assertThat(context.theme.resolveAttribute(attr, value, true)).isTrue()
        return value.resourceId
    }

    @Test
    fun popupMenusUseTheAppStyles() {
        assertThat(resolve(AppCompatR.attr.popupMenuStyle)).isEqualTo(R.style.App_PopupMenu)
        assertThat(resolve(AppCompatR.attr.actionOverflowMenuStyle)).isEqualTo(R.style.App_PopupMenu_Overflow)
        assertThat(resolve(AppCompatR.attr.listPopupWindowStyle)).isEqualTo(R.style.App_PopupMenu)
        assertThat(resolve(AppCompatR.attr.textAppearanceLargePopupMenu))
            .isEqualTo(R.style.TextAppearance_App_PopupMenu)
    }
}
