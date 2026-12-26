package com.plantdiseases.app.ui.result

import android.widget.ImageView
import android.widget.TextView
import androidx.annotation.ColorRes
import androidx.annotation.DrawableRes
import androidx.annotation.StringRes
import com.google.android.material.card.MaterialCardView
import com.plantdiseases.app.R

/** Label, colours and icon of the verdict card. */
internal enum class ResultLook(
    @StringRes val label: Int,
    @ColorRes val ink: Int,
    @ColorRes val background: Int,
    @DrawableRes val icon: Int,
    private val tintIcon: Boolean,
) {
    INCONCLUSIVE(
        R.string.status_inconclusive,
        R.color.neutral_blue,
        R.color.neutral_blue_bg,
        R.drawable.ic_warning,
        true,
    ),
    NOT_A_PLANT(R.string.status_not_a_plant, R.color.neutral_blue, R.color.neutral_blue_bg, R.drawable.ic_warning, true),
    UNCERTAIN_HEALTHY(
        R.string.status_uncertain_healthy,
        R.color.warning_amber,
        R.color.warning_amber_bg,
        R.drawable.ic_warning,
        true,
    ),

    /** A live scan's likely diagnosis without one clear photo behind it. */
    UNCERTAIN_DISEASE(
        R.string.status_uncertain_disease,
        R.color.warning_amber,
        R.color.warning_amber_bg,
        R.drawable.ic_warning,
        true,
    ),
    HEALTHY(R.string.status_healthy, R.color.healthy_green, R.color.healthy_green_bg, R.drawable.ic_healthy, false),
    DISEASE(R.string.status_disease, R.color.disease_red, R.color.disease_red_bg, R.drawable.ic_disease, false),
    ;

    fun apply(card: MaterialCardView, labelView: TextView, iconView: ImageView) {
        val context = card.context
        labelView.setText(label)
        labelView.setTextColor(context.getColor(ink))
        iconView.setImageResource(icon)
        if (tintIcon) iconView.setColorFilter(context.getColor(ink)) else iconView.clearColorFilter()
        card.setCardBackgroundColor(context.getColor(background))
    }
}
