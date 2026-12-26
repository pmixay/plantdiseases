package com.plantdiseases.app.ui.onboarding

import android.graphics.Color
import android.graphics.drawable.Animatable
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.ViewCompat
import com.google.android.material.bottomnavigation.BottomNavigationView
import com.google.android.material.button.MaterialButton
import com.google.android.material.chip.ChipGroup
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.plantdiseases.app.R
import com.plantdiseases.app.ui.community.forum.ForumUi
import kotlin.math.roundToInt

/** Reuse the production views, without starting CameraX, a repository or a post. */
internal class TourControls(
    private val inflater: LayoutInflater,
    private val column: LinearLayout,
    private val state: Int,
    private val select: (Int, Boolean) -> Unit,
) {
    private val ctx = inflater.context
    private fun dp(value: Int) = (value * ctx.resources.displayMetrics.density).roundToInt()
    private var dialog: androidx.appcompat.app.AlertDialog? = null
    fun dismiss() = dialog?.dismiss()
    private var other = state and OTHER != 0
    val leaf get() = if (other) R.drawable.tour_canopy else R.drawable.onboarding_intro_leaf
    private val alternate get() = if (other) R.drawable.onboarding_intro_leaf else R.drawable.tour_canopy
    private fun detach(view: View) = (view.parent as ViewGroup).removeView(view)

    private fun pill(textId: Int) = TextView(ctx).apply {
        setText(textId)
        setTextColor(Color.WHITE)
        textSize = 14f
        gravity = Gravity.CENTER
        setPadding(dp(13), dp(8), dp(13), dp(8))
        background = GradientDrawable().apply {
            cornerRadius = dp(25).toFloat()
            setColor(ctx.getColor(R.color.forum_photo_scrim))
        }
    }

    fun camera(next: () -> Unit): OnboardingIntroArtwork {
        val camera = inflater.inflate(R.layout.fragment_camera, column, false)
        val controls = camera.findViewById<View>(R.id.controls_panel)
        detach(controls)
        val hero = FrameLayout(ctx)
        val sample = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            setImageResource(leaf)
        }
        hero.addView(sample, FrameLayout.LayoutParams(-1, -1))
        val light = OnboardingIntroArtwork(ctx)
        hero.addView(light, FrameLayout.LayoutParams(-1, -1))
        hero.addView(
            pill(R.string.tour_sample_photo),
            FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.START).apply {
                marginStart = dp(12)
                topMargin = dp(14)
            }
        )
        hero.addView(
            pill(R.string.tour_trigger),
            FrameLayout.LayoutParams(-2, -2, Gravity.CENTER_HORIZONTAL or Gravity.BOTTOM).apply {
                bottomMargin = dp(39)
                setMargins(dp(10), 0, dp(10), dp(39))
            }
        )
        column.addView(hero, LinearLayout.LayoutParams(-1, dp(232), 1f))
        column.addView(controls, LinearLayout.LayoutParams(-1, -2).apply { topMargin = -dp(24) })
        controls.findViewById<ImageView>(R.id.btn_capture).apply {
            setOnClickListener {
                if (android.animation.ValueAnimator.areAnimatorsEnabled()) (drawable as? Animatable)?.start()
                next()
            }
        }
        controls.findViewById<MaterialButton>(R.id.btn_flash).apply {
            visibility = View.VISIBLE
            setOnClickListener {
                light.lit = !light.lit
                isSelected = light.lit
                setIconResource(if (light.lit) R.drawable.ic_flash_on else R.drawable.ic_flash_off)
            }
        }
        controls.findViewById<View>(R.id.btn_gallery).setOnClickListener {
            other = !other
            select(OTHER, other)
            sample.setImageResource(leaf)
        }
        val nav = inflater.inflate(R.layout.tour_navigation, column, false) as BottomNavigationView
        nav.menu.findItem(R.id.cameraFragment).isChecked = true
        nav.setOnItemSelectedListener { false }
        nav.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        nav.isSaveEnabled = false
        // The tour's root already pads for the system bars. The bar's own inset
        // padding would add the navigation bar's height a second time.
        ViewCompat.setOnApplyWindowInsetsListener(nav) { _, insets -> insets }
        column.addView(nav)
        return light
    }

    val spaces = listOf(R.string.tour_general, R.string.tour_pests, R.string.tour_fungus)
    val conditions by lazy {
        listOf(ctx.getString(R.string.forum_condition_unknown)) + ForumUi.DIAGNOSIS_KEYS.map { ForumUi.conditionLabel(ctx, it) }
    }
    var topic = when {
        state and PESTS != 0 -> 1
        state and FUNGUS != 0 -> 2
        else -> 0
    }
        private set
    var tip = state and TIP != 0
        private set
    var condition = (state shr CONDITION_SHIFT).takeIf { it in 0..ForumUi.DIAGNOSIS_KEYS.size } ?: 0
        private set

    fun draft() {
        val layout = inflater.inflate(R.layout.activity_forum_compose, column, false)
        val form = layout.findViewById<View>(R.id.til_title).parent as LinearLayout
        detach(form)
        // The last child describes data processing for real publications.
        form.removeViewAt(form.childCount - 1)
        form.setPadding(dp(16), dp(2), dp(16), dp(8))
        val note = TextView(ctx).apply {
            setText(R.string.tour_local)
            setTextColor(ctx.getColor(R.color.on_surface))
            textSize = 15f
            setPadding(dp(16), dp(6), dp(16), dp(5))
        }
        column.addView(note)
        column.addView(form)
        val title = form.findViewById<EditText>(R.id.et_title)
        val body = form.findViewById<EditText>(R.id.et_body)
        val plant = form.findViewById<EditText>(R.id.et_species)
        val space = form.findViewById<TextView>(R.id.tv_space)
        val problem = form.findViewById<TextView>(R.id.tv_condition)
        val kind = form.findViewById<ChipGroup>(R.id.chip_kind)
        for (field in listOf(title, body, plant)) {
            val box = field.parent.parent as com.google.android.material.textfield.TextInputLayout
            box.isHintAnimationEnabled = false
            box.isExpandedHintEnabled = false
            field.isFocusable = false
            field.isClickable = false
            field.isLongClickable = false
            field.isSaveEnabled = false
            field.textSize = 16f
        }
        plant.setText(R.string.tour_dracaena)
        kind.check(if (tip) R.id.chip_tip else R.id.chip_question)
        fun refresh() {
            title.setText(if (tip) R.string.tour_tip_title else R.string.tour_post)
            body.setText(
                when {
                    tip -> R.string.tour_tip_body
                    topic == 1 -> R.string.tour_post2
                    else -> R.string.tour_post1
                }
            )
            space.text = ctx.getString(R.string.forum_field_space, ctx.getString(spaces[topic]))
            problem.text = ctx.getString(R.string.forum_field_condition, conditions[condition])
        }
        refresh()
        kind.setOnCheckedStateChangeListener { _, ids ->
            tip = R.id.chip_tip in ids
            select(TIP, tip)
            refresh()
        }
        val strip = form.findViewById<LinearLayout>(R.id.ll_photos)
        val add = form.findViewById<View>(R.id.btn_add_photo)
        fun thumb(asset: Int) = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            setImageResource(asset)
            background = GradientDrawable().apply {
                cornerRadius = dp(13).toFloat()
                setColor(Color.BLACK)
            }
            clipToOutline = true
            contentDescription = ctx.getString(R.string.tour_sample_photo)
        }
        fun attach(view: View, index: Int) {
            val side = add.layoutParams.width
            strip.addView(view, index, LinearLayout.LayoutParams(side, side).apply { marginEnd = dp(8) })
        }
        attach(thumb(leaf), 0)
        val extra = thumb(alternate).apply { id = R.id.tour_extra }
        attach(extra, 1)
        fun toggle(added: Boolean) {
            extra.visibility = if (added) View.VISIBLE else View.GONE
            add.visibility = if (added) View.GONE else View.VISIBLE
        }
        toggle(state and EXTRA != 0)
        add.setOnClickListener {
            select(EXTRA, true)
            toggle(true)
        }
        extra.setOnClickListener {
            select(EXTRA, false)
            toggle(false)
        }
        space.setOnClickListener {
            dialog = MaterialAlertDialogBuilder(ctx).setTitle(R.string.forum_spaces)
                .setItems(spaces.map { ctx.getString(it) }.toTypedArray()) { _, index ->
                    topic = index
                    select(PESTS, index == 1)
                    select(FUNGUS, index == 2)
                    refresh()
                }.show()
        }
        problem.setOnClickListener {
            dialog = MaterialAlertDialogBuilder(ctx).setTitle(R.string.forum_field_condition_title)
                .setItems(conditions.toTypedArray()) { _, index ->
                    condition = index
                    for (bit in 0..3) select(1 shl (CONDITION_SHIFT + bit), index and (1 shl bit) != 0)
                    refresh()
                }.show()
        }
    }

    private companion object {
        const val PESTS = 4
        const val FUNGUS = 32
        const val TIP = 64
        const val OTHER = 128
        const val EXTRA = 256
        const val CONDITION_SHIFT = 9
    }
}
