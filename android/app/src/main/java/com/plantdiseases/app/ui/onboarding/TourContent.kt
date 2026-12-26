package com.plantdiseases.app.ui.onboarding

import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.LayoutInflater
import android.view.View
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import com.plantdiseases.app.R
import kotlin.math.roundToInt

/** One scrollable, disposable page. Only the current and incoming pages coexist. */
internal class TourContent(
    private val inflater: LayoutInflater,
    private val page: TourPage,
    private val choices: Int,
    private val next: () -> Unit,
    private val select: (Int, Boolean) -> Unit,
) {
    private val ctx = inflater.context
    private val compact = ctx.resources.configuration.screenHeightDp < 695
    private val paper = ctx.getColor(R.color.background)
    private val ink = ctx.getColor(R.color.on_surface)
    private val green = ctx.getColor(R.color.forum_ai_fg)
    private val soft = ctx.getColor(R.color.surface_container)
    private val mint = ctx.getColor(R.color.primary_light)
    private val outline = ctx.getColor(R.color.forum_card_stroke)
    private val column = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }
    val root = ScrollView(ctx).apply {
        isFillViewport = true
        setBackgroundColor(paper)
        addView(column, FrameLayout.LayoutParams(-1, -2))
    }
    val panel = LinearLayout(ctx).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16), dp(if (compact) 14 else 19), dp(16), dp(8))
    }
    var finder: OnboardingIntroArtwork? = null
        private set

    private fun dp(value: Int) = (value * ctx.resources.displayMetrics.density).roundToInt()

    private fun box(color: Int, radius: Int, line: Int? = null) = GradientDrawable().apply {
        cornerRadius = dp(radius).toFloat()
        setColor(color)
        line?.let { setStroke(dp(1), it) }
    }

    private fun label(id: Int, size: Int = 16, bold: Boolean = false) = TextView(ctx).apply {
        setText(id)
        textSize = size.toFloat()
        setTextColor(ink)
        if (bold) typeface = Typeface.DEFAULT_BOLD
        includeFontPadding = false
        setLineSpacing(dp(2).toFloat(), 1f)
        if (size >= 19) {
            setTextAppearance(R.style.TextAppearance_App_Headline)
            if (compact) textSize = 22f
        }
    }

    private fun LinearLayout.attach(view: View, top: Int = 0, w: Int = -1, h: Int = -2, weight: Float = 0f) {
        addView(view, LinearLayout.LayoutParams(w, h, weight).apply { topMargin = dp(top) })
    }

    private fun photo(id: Int, radius: Int = 0) = ImageView(ctx).apply {
        scaleType = ImageView.ScaleType.CENTER_CROP
        setImageResource(id)
        if (radius > 0) {
            background = box(soft, radius)
            clipToOutline = true
        }
    }

    private fun banner(id: Int, min: Int, tag: Int = 0) {
        val hero = FrameLayout(ctx).apply {
            background = GradientDrawable().apply {
                cornerRadius = resources.getDimension(R.dimen.radius_lg)
                setColor(soft)
            }
            clipToOutline = true
        }
        val art = when (id) {
            R.drawable.tour_window, R.drawable.tour_relief, R.drawable.tour_worry -> LivingIllustration(ctx, id)
            else -> photo(id)
        }
        hero.addView(art, FrameLayout.LayoutParams(-1, -1))
        if (tag != 0) {
            val badge = label(tag, 13, true).apply {
                setTextColor(ctx.getColor(R.color.forum_on_photo))
                setPadding(dp(12), dp(7), dp(12), dp(7))
                background = box(ctx.getColor(R.color.forum_photo_scrim), 16)
            }
            hero.addView(
                badge,
                FrameLayout.LayoutParams(-2, -2, Gravity.START or Gravity.TOP).apply {
                    leftMargin = dp(12)
                    topMargin = dp(12)
                }
            )
        }
        val height = when {
            !compact -> min
            page == TourPage.WELCOME -> 180
            page == TourPage.RESULT -> 160
            else -> 94
        }
        val inset = ctx.resources.getDimensionPixelSize(R.dimen.space_lg)
        column.addView(
            hero,
            LinearLayout.LayoutParams(-1, dp(height), 1f).apply {
                marginStart = inset
                marginEnd = inset
            }
        )
        column.attach(panel)
    }

    private fun heading(title: Int, body: Int, large: Boolean = false) {
        panel.attach(
            label(
                title,
                24,
                true
            ).apply {
                id = R.id.intro_scene_title
                isAccessibilityHeading = true
            }
        )
        panel.attach(
            label(
                body,
                if (compact) {
                    15
                } else if (large) {
                    17
                } else {
                    16
                }
            ).apply {
                id = R.id.intro_scene_body
                setLineSpacing(dp(4).toFloat(), 1f)
            },
            9
        )
    }

    private fun choices(first: Int, second: Int, flag: Int, vertical: Boolean = false, change: (Boolean) -> Unit = {}) {
        val options = LinearLayout(ctx).apply {
            orientation = if (vertical) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL
        }
        val items = listOf(label(first, 15, true), label(second, 15, true))
        fun highlight(which: Boolean) {
            items.forEachIndexed { index, item ->
                val selected = (index == 1) == which
                item.isSelected = selected
                item.background = box(if (selected) mint else paper, 15, if (selected) green else outline)
                val check = if (selected) ctx.getDrawable(R.drawable.ic_check)?.mutate() else null
                check?.apply {
                    setTint(ink)
                    setBounds(0, 0, dp(18), dp(18))
                }
                item.setCompoundDrawablesRelative(null, null, check, null)
            }
        }
        items.forEachIndexed { index, item ->
            item.id = if (index == 0) R.id.tour_first else R.id.tour_second
            item.setPadding(dp(12), dp(9), dp(12), dp(9))
            item.minHeight = dp(50)
            item.gravity = if (vertical) Gravity.CENTER_VERTICAL else Gravity.CENTER
            item.compoundDrawablePadding = dp(5)
            item.setOnClickListener {
                val secondSelected = index == 1
                select(flag, secondSelected)
                highlight(secondSelected)
                change(secondSelected)
            }
            if (vertical) {
                options.attach(item, index * 8)
            } else {
                options.addView(item, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(index * 8) })
            }
        }
        highlight(choices and flag != 0)
        panel.attach(options, 15)
    }

    private fun advice() {
        val water = choices and QUESTION != 0
        val messages = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            background = box(ctx.getColor(R.color.surface), 18, outline)
            val inset = dp(if (compact) 8 else 13)
            setPadding(inset, inset, inset, inset)
        }
        val title = label(R.string.tour_context, 14, true)
        title.setCompoundDrawablesRelativeWithIntrinsicBounds(R.drawable.ic_doctor_chat, 0, 0, 0)
        title.compoundDrawableTintList = android.content.res.ColorStateList.valueOf(green)
        title.compoundDrawablePadding = dp(8)
        title.gravity = Gravity.CENTER_VERTICAL
        messages.attach(title)
        val q = label(if (water) R.string.tour_question2 else R.string.tour_question1, 15).apply {
            setBackgroundResource(R.drawable.bg_chat_bubble_user)
            setPadding(dp(12), dp(10), dp(12), dp(10))
        }
        messages.addView(
            q,
            LinearLayout.LayoutParams(-2, -2).apply {
                gravity = Gravity.END
                topMargin = dp(12)
                marginStart = dp(18)
            }
        )
        messages.attach(
            label(if (water) R.string.tour_answer2 else R.string.tour_answer1, 15).apply {
                setBackgroundResource(R.drawable.bg_chat_bubble_bot)
                setPadding(dp(12), dp(11), dp(12), dp(11))
            },
            10
        )
        panel.attach(messages)
        panel.attach(label(R.string.tour_note), 14)
    }

    private fun garden() {
        heading(R.string.tour_saved, R.string.tour_saved_body)
        val room = inflater.inflate(R.layout.item_room_card, panel, false)
        room.isClickable = true
        room.isLongClickable = false
        room.isFocusable = true
        room.findViewById<TextView>(R.id.room_name).setText(if (choices and ROOM != 0) R.string.tour_study else R.string.tour_living)
        room.findViewById<TextView>(R.id.room_plant_count).setText(R.string.tour_plants)

        val thumbs = room.findViewById<LinearLayout>(R.id.room_thumb_row)
        for (resource in listOf(R.drawable.tour_tree, R.drawable.tour_neighbor04, R.drawable.tour_neighbor03)) {
            thumbs.addView(photo(resource, 12), LinearLayout.LayoutParams(dp(if (compact) 43 else 60), dp(if (compact) 43 else 60)).apply { marginEnd = dp(8) })
        }
        panel.attach(room, 12)
        val profile = inflater.inflate(R.layout.item_plant_card, panel, false)
        val preview = profile.findViewById<ImageView>(R.id.plant_thumb)
        preview.setImageResource(controls.leaf)
        preview.clipToOutline = true
        profile.findViewById<TextView>(R.id.plant_name).setText(R.string.tour_nickname)
        profile.findViewById<TextView>(R.id.plant_subtitle).apply {
            setText(R.string.tour_today)
            maxLines = 3
        }
        profile.isLongClickable = false
        panel.attach(profile, 12)
        fun showScan(open: Boolean) {
            room.visibility = if (open) View.GONE else View.VISIBLE
            profile.visibility = if (open) View.VISIBLE else View.GONE
            panel.findViewById<TextView>(R.id.intro_scene_body).setText(if (open) R.string.tour_saved_scan else R.string.tour_saved_body)
        }
        showScan(choices and SCAN != 0)
        room.setOnClickListener {
            select(SCAN, true)
            showScan(true)
        }
        profile.setOnClickListener {
            select(SCAN, false)
            showScan(false)
        }
    }

    private val controls = TourControls(inflater, column, choices, select)
    fun dismiss() = controls.dismiss()

    private fun thread() {
        val pests = controls.topic == 1
        val tip = controls.tip
        if (compact) {
            panel.attach(label(R.string.tour_response, 22, true))
        } else {
            heading(R.string.tour_response, R.string.tour_respond)
        }
        val summary = LinearLayout(ctx).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10), dp(10), dp(10), dp(10))
            background = box(soft, 16)
        }
        summary.attach(photo(controls.leaf, 10), w = dp(58), h = dp(58))
        val caption = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), 0, 0, 0)
        }
        caption.attach(label(controls.spaces[controls.topic], 13).apply { if (controls.condition != 0) text = "$text, ${controls.conditions[controls.condition]}" })
        caption.attach(label(if (tip) R.string.tour_tip_title else R.string.tour_post, 16, true), 4)
        summary.attach(caption)
        panel.attach(summary, 13)
        val reply = inflater.inflate(R.layout.item_forum_answer, panel, false)
        reply.setPadding(0, dp(8), 0, 0)
        reply.findViewById<View>(R.id.btn_more).visibility = View.GONE
        reply.findViewById<View>(R.id.actions).visibility = View.GONE
        reply.findViewById<TextView>(R.id.tv_time).setText(R.string.tour_sample_reply)
        val more = label(R.string.tour_more, 15, true).apply {
            id = R.id.tour_more
            gravity = Gravity.CENTER_VERTICAL
            setTextColor(ctx.getColor(R.color.forum_ai_fg))
            minHeight = dp(48)
        }
        var second = choices and ANSWER != 0
        fun answer() {
            val author = ctx.getString(if (second) R.string.tour_second else R.string.tour_name)
            reply.findViewById<TextView>(R.id.tv_author).text = author
            reply.findViewById<TextView>(R.id.tv_avatar).text = author.take(1)
            reply.findViewById<TextView>(R.id.tv_body).apply {
                setTextIsSelectable(false)
                setText(
                    when {
                        tip -> if (second) R.string.tour_tip_next else R.string.tour_tip_first
                        second && pests -> R.string.tour_other2
                        second -> R.string.tour_other1
                        pests -> R.string.tour_response2
                        else -> R.string.tour_response1
                    },
                )
            }
        }
        answer()
        more.setOnClickListener {
            second = !second
            select(ANSWER, second)
            answer()
        }
        panel.attach(reply, 5)
        panel.attach(more)
    }

    init {
        when (page) {
            TourPage.WELCOME -> {
                banner(R.drawable.tour_worry, 240)
                heading(R.string.tour_hello, R.string.tour_story, true)
            }
            TourPage.CAMERA -> {
                finder = controls.camera(next)
            }
            TourPage.RESULT -> {
                banner(controls.leaf, 210, R.string.tour_example)
                panel.attach(
                    label(R.string.tour_possible, 14, true).apply {
                        setTextColor(green)
                        setPadding(0, 0, 0, dp(4))
                    }
                )
                heading(R.string.tour_finding, R.string.tour_detail, true)
            }
            TourPage.DOCTOR -> {
                banner(R.drawable.tour_glass, 130, R.string.tour_context)
                heading(R.string.tour_choose, R.string.tour_advice)
                choices(R.string.tour_question1, R.string.tour_question2, QUESTION, true)
            }
            TourPage.ADVICE -> {
                banner(R.drawable.tour_glass, 115, R.string.tour_sample_reply)
                advice()
            }
            TourPage.ROOM -> {
                banner(R.drawable.tour_window, 155)
                heading(R.string.tour_where, R.string.tour_where_body)
                choices(R.string.tour_living, R.string.tour_study, ROOM)
            }
            TourPage.GARDEN -> {
                banner(R.drawable.tour_window, 125, R.string.tour_example)
                garden()
            }
            TourPage.DRAFT -> {
                controls.draft()
            }
            TourPage.THREAD -> {
                banner(R.drawable.tour_relief, 130)
                thread()
            }
        }
    }

    private companion object {
        const val QUESTION = 1
        const val ROOM = 2
        const val ANSWER = 8
        const val SCAN = 16
    }
}
