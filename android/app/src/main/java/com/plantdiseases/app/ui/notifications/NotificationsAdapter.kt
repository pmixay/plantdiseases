package com.plantdiseases.app.ui.notifications

import android.content.res.ColorStateList
import android.text.format.DateUtils
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.TextView
import androidx.annotation.ColorRes
import androidx.annotation.DrawableRes
import androidx.annotation.StringRes
import androidx.core.content.ContextCompat
import androidx.recyclerview.widget.RecyclerView
import com.google.android.material.button.MaterialButton
import com.plantdiseases.app.R
import com.plantdiseases.app.data.local.NotificationEntity
import com.plantdiseases.app.data.model.ActiveSanction
import com.plantdiseases.app.data.model.ModNotice
import com.plantdiseases.app.data.repository.ForumNotificationSync

/**
 * The notification centre's list: unread rows under "New", the rest under
 * "Earlier". Headers are rows of their own; [itemAt] returns null for them,
 * which also keeps them from being swiped away.
 *
 * A moderator's decision opens in place ([toggle]): its details come from
 * [setDecisions], the decisions the Community sync last fetched, with the
 * Appeal and Open buttons. A row opened while unread stays under "New" until
 * the screen closes, so reading it does not move it.
 */
class NotificationsAdapter(
    private val onClick: (NotificationEntity) -> Unit,
    private val onAppeal: (ModNotice) -> Unit = {},
    private val onOpenPost: (String) -> Unit = {},
) : RecyclerView.Adapter<RecyclerView.ViewHolder>() {

    private sealed interface Row {
        data class Header(@StringRes val text: Int) : Row
        data class Item(val entity: NotificationEntity) : Row
    }

    private var rows: MutableList<Row> = mutableListOf()
    private var decisions: Map<String, ModNotice> = emptyMap()
    private var sanction: ActiveSanction? = null
    private var sanctionOn: String? = null
    private var decisionsLoaded = false
    private var expanded: Long? = null
    private val keptNew = mutableSetOf<Long>()

    fun submit(items: List<NotificationEntity>) {
        val (unread, read) = items.partition { it.readAt == null || it.id in keptNew }
        rows = buildList {
            if (unread.isNotEmpty()) {
                add(Row.Header(R.string.notifications_section_new))
                unread.forEach { add(Row.Item(it)) }
            }
            if (read.isNotEmpty()) {
                add(Row.Header(R.string.notifications_section_earlier))
                read.forEach { add(Row.Item(it)) }
            }
        }.toMutableList()
        notifyDataSetChanged()
    }

    fun itemAt(position: Int): NotificationEntity? = (rows.getOrNull(position) as? Row.Item)?.entity

    /** The decisions as last fetched; [loaded] is false until a fetch ended, so
     *  an open row says "loading" rather than "could not load". An active mute
     *  or ban shows on the newest mute or ban decision. */
    fun setDecisions(notices: List<ModNotice>, active: ActiveSanction?, loaded: Boolean) {
        decisions = notices.associateBy { it.actionId }
        sanction = active
        sanctionOn = notices.filter { it.action == "mute" || it.action == "ban" }.maxByOrNull { it.createdAt }?.actionId
        decisionsLoaded = loaded
        notifyDataSetChanged()
    }

    /** Opens or closes a decision row. */
    fun toggle(item: NotificationEntity) {
        if (item.readAt == null) keptNew += item.id
        expanded = if (expanded == item.id) null else item.id
        notifyDataSetChanged()
    }

    /** Opens the row of decision [actionId]; its position, or -1 when the list has none. */
    fun expand(actionId: String): Int {
        val position = rows.indexOfFirst {
            it is Row.Item && ForumNotificationSync.decisionId(it.entity.deeplink) == actionId
        }
        val item = itemAt(position) ?: return -1
        if (item.readAt == null) keptNew += item.id
        expanded = item.id
        notifyDataSetChanged()
        return position
    }

    /** Removes a row and, if it was the last under its heading, the heading. */
    fun removeAt(position: Int) {
        if (itemAt(position) == null) return
        rows.removeAt(position)
        notifyItemRemoved(position)
        val above = position - 1
        val headingAlone = rows.getOrNull(above) is Row.Header && rows.getOrNull(position) !is Row.Item
        if (headingAlone) {
            rows.removeAt(above)
            notifyItemRemoved(above)
        }
    }

    /** Notification rows only; headings don't count. */
    fun notificationCount(): Int = rows.count { it is Row.Item }

    override fun getItemViewType(position: Int): Int = if (rows[position] is Row.Header) TYPE_HEADER else TYPE_ITEM

    override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): RecyclerView.ViewHolder {
        val inflater = LayoutInflater.from(parent.context)
        return if (viewType == TYPE_HEADER) {
            HeaderVH(inflater.inflate(R.layout.item_notification_header, parent, false) as TextView)
        } else {
            VH(inflater.inflate(R.layout.item_notification, parent, false))
        }
    }

    override fun onBindViewHolder(holder: RecyclerView.ViewHolder, position: Int) {
        when (val row = rows[position]) {
            is Row.Header -> (holder as HeaderVH).text.setText(row.text)
            is Row.Item -> (holder as VH).bind(row.entity)
        }
    }

    override fun getItemCount(): Int = rows.size

    private class HeaderVH(val text: TextView) : RecyclerView.ViewHolder(text)

    private inner class VH(itemView: View) : RecyclerView.ViewHolder(itemView) {
        private val dot: View = itemView.findViewById(R.id.dot_notification_unread)
        private val icon: ImageView = itemView.findViewById(R.id.iv_notification_icon)
        private val title: TextView = itemView.findViewById(R.id.tv_notification_title)
        private val body: TextView = itemView.findViewById(R.id.tv_notification_body)
        private val time: TextView = itemView.findViewById(R.id.tv_notification_time)
        private val details: View = itemView.findViewById(R.id.decision_details)
        private val post: TextView = itemView.findViewById(R.id.tv_decision_post)
        private val sanctionText: TextView = itemView.findViewById(R.id.tv_decision_sanction)
        private val meta: TextView = itemView.findViewById(R.id.tv_decision_meta)
        private val appealButton: MaterialButton = itemView.findViewById(R.id.btn_decision_appeal)
        private val openButton: MaterialButton = itemView.findViewById(R.id.btn_decision_open)

        fun bind(item: NotificationEntity) {
            val context = itemView.context
            dot.visibility = if (item.readAt == null) View.VISIBLE else View.GONE
            val style = Style.of(item.type)
            icon.setImageResource(style.icon)
            icon.imageTintList = ColorStateList.valueOf(ContextCompat.getColor(context, style.foreground))
            icon.backgroundTintList = ColorStateList.valueOf(ContextCompat.getColor(context, style.background))
            title.text = item.title
            body.text = item.body
            time.text = DateUtils.getRelativeTimeSpanString(
                item.createdAt,
                System.currentTimeMillis(),
                DateUtils.MINUTE_IN_MILLIS,
                DateUtils.FORMAT_ABBREV_RELATIVE,
            )
            itemView.setOnClickListener { onClick(item) }
            val isOpen = item.id == expanded && item.type == ForumNotificationSync.TYPE_DECISION
            body.maxLines = if (isOpen) Int.MAX_VALUE else 2
            details.visibility = if (isOpen) View.VISIBLE else View.GONE
            if (isOpen) bindDecision(ForumNotificationSync.decisionId(item.deeplink)?.let { decisions[it] })
        }

        private fun bindDecision(notice: ModNotice?) {
            val context = itemView.context
            if (notice == null) {
                post.visibility = View.VISIBLE
                post.setText(if (decisionsLoaded) R.string.mod_notice_unavailable else R.string.mod_notice_loading)
                listOf(sanctionText, meta, appealButton, openButton).forEach { it.visibility = View.GONE }
                return
            }
            val title = notice.postTitle?.takeIf { it.isNotBlank() }
            post.visibility = if (title == null) View.GONE else View.VISIBLE
            post.text = title?.let { context.getString(R.string.forum_quoted, it) }
            val active = sanction?.takeIf { notice.actionId == sanctionOn }
            sanctionText.visibility = if (active == null) View.GONE else View.VISIBLE
            sanctionText.text = active?.let { sanctionLine(it) }
            val metaText = listOfNotNull(
                context.getString(R.string.mod_notice_automatic).takeIf { notice.automatic },
                notice.appealState?.let { context.getString(appealState(it)) },
            ).joinToString(", ")
            meta.visibility = if (metaText.isEmpty()) View.GONE else View.VISIBLE
            meta.text = metaText
            appealButton.visibility = if (notice.canAppeal) View.VISIBLE else View.GONE
            appealButton.setOnClickListener { onAppeal(notice) }
            val postId = notice.postId?.takeIf { notice.action != "remove" }
            openButton.visibility = if (postId == null) View.GONE else View.VISIBLE
            openButton.setOnClickListener { postId?.let(onOpenPost) }
        }

        private fun sanctionLine(active: ActiveSanction): String {
            val context = itemView.context
            val until = active.until?.let {
                DateUtils.formatDateTime(context, it * MILLIS, DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_TIME)
            }
            return when {
                active.kind == "ban" && until == null -> context.getString(R.string.mod_notice_banned)
                active.kind == "ban" -> context.getString(R.string.mod_notice_banned_until, until)
                else -> context.getString(R.string.mod_notice_muted_until, until.orEmpty())
            }
        }
    }

    @StringRes
    private fun appealState(state: String): Int = when (state) {
        "overturned" -> R.string.mod_appeal_state_overturned
        "upheld" -> R.string.mod_appeal_state_upheld
        else -> R.string.mod_appeal_state_pending
    }

    /** Icon and colours per notification type. */
    private enum class Style(
        @DrawableRes val icon: Int,
        @ColorRes val foreground: Int,
        @ColorRes val background: Int,
    ) {
        ANSWER(R.drawable.ic_comment, R.color.warning_amber, R.color.warning_amber_bg),
        ACCEPTED(R.drawable.ic_check, R.color.primary, R.color.primary_light),
        DECISION(R.drawable.ic_flag, R.color.disease_red, R.color.disease_red_bg),
        SCAN_REPLY(R.drawable.ic_community, R.color.primary, R.color.primary_light),
        REMINDER(R.drawable.ic_watering, R.color.neutral_blue, R.color.neutral_blue_bg),
        GARDEN(R.drawable.ic_garden, R.color.primary, R.color.primary_light),
        OTHER(R.drawable.ic_bell, R.color.on_surface_secondary, R.color.surface_container),
        ;

        companion object {
            fun of(type: String): Style = when (type) {
                ForumNotificationSync.TYPE_ANSWER -> ANSWER
                ForumNotificationSync.TYPE_ACCEPTED -> ACCEPTED
                ForumNotificationSync.TYPE_DECISION -> DECISION
                "community" -> SCAN_REPLY
                "reminder" -> REMINDER
                "garden" -> GARDEN
                else -> OTHER
            }
        }
    }

    private companion object {
        const val TYPE_HEADER = 0
        const val TYPE_ITEM = 1
        const val MILLIS = 1000L
    }
}
