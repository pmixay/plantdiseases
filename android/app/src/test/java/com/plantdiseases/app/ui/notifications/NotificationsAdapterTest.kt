package com.plantdiseases.app.ui.notifications

import android.app.Application
import android.content.Context
import android.view.ContextThemeWrapper
import android.view.View
import android.widget.FrameLayout
import android.widget.TextView
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.data.local.NotificationEntity
import com.plantdiseases.app.data.model.ActiveSanction
import com.plantdiseases.app.data.model.ModNotice
import com.plantdiseases.app.data.repository.ForumNotificationSync
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** A moderator's decision opens in place, with its Appeal button, instead of
 *  leading to a page of its own; other rows keep their single line of body. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class NotificationsAdapterTest {

    private val context = ContextThemeWrapper(
        ApplicationProvider.getApplicationContext<Context>(),
        R.style.Theme_PlantDiseases,
    )
    private val parent = FrameLayout(context)

    private val decision = NotificationEntity(
        id = 1,
        type = ForumNotificationSync.TYPE_DECISION,
        title = "A moderator's decision",
        body = "Post removed: Spam",
        deeplink = "forum_decision:m1",
        createdAt = 20,
    )
    private val answer = NotificationEntity(
        id = 2,
        type = ForumNotificationSync.TYPE_ANSWER,
        title = "New answer",
        body = "Ann answered",
        deeplink = "forum_post:p1",
        createdAt = 10,
    )

    private fun bound(adapter: NotificationsAdapter, position: Int): View {
        val holder = adapter.createViewHolder(parent, adapter.getItemViewType(position))
        adapter.bindViewHolder(holder, position)
        return holder.itemView
    }

    private fun NotificationsAdapter.positionOf(id: Long): Int = (0 until itemCount).first { itemAt(it)?.id == id }

    @Test
    fun aDecisionOpensInPlaceWithTheAppealButton() {
        val appealed = mutableListOf<String>()
        val adapter = NotificationsAdapter(onClick = {}, onAppeal = { appealed += it.actionId })
        adapter.submit(listOf(decision, answer))
        adapter.setDecisions(
            listOf(ModNotice(actionId = "m1", action = "ban", postTitle = "Fig", canAppeal = true, createdAt = 20)),
            ActiveSanction(kind = "ban"),
            loaded = true,
        )
        val position = adapter.positionOf(decision.id)
        assertThat(bound(adapter, position).findViewById<View>(R.id.decision_details).visibility).isEqualTo(View.GONE)

        adapter.toggle(decision)
        val row = bound(adapter, position)

        assertThat(row.findViewById<View>(R.id.decision_details).visibility).isEqualTo(View.VISIBLE)
        assertThat(row.findViewById<TextView>(R.id.tv_decision_post).text.toString()).contains("Fig")
        assertThat(row.findViewById<View>(R.id.tv_decision_sanction).visibility).isEqualTo(View.VISIBLE)
        val appeal = row.findViewById<View>(R.id.btn_decision_appeal)
        assertThat(appeal.visibility).isEqualTo(View.VISIBLE)
        appeal.performClick()
        assertThat(appealed).containsExactly("m1")
        // Other rows never open.
        val other = bound(adapter, adapter.positionOf(answer.id))
        assertThat(other.findViewById<View>(R.id.decision_details).visibility).isEqualTo(View.GONE)
    }

    @Test
    fun readingAnOpenDecisionKeepsItUnderNew() {
        val adapter = NotificationsAdapter(onClick = {})
        adapter.submit(listOf(decision, answer.copy(readAt = 5)))
        val before = adapter.positionOf(decision.id)

        adapter.expand("m1")
        adapter.submit(listOf(decision.copy(readAt = 30), answer.copy(readAt = 5)))

        assertThat(adapter.positionOf(decision.id)).isEqualTo(before)
        assertThat(adapter.itemCount).isEqualTo(4) // New, the decision, Earlier, the answer
    }

    @Test
    fun aDecisionNotFetchedSaysSoAndOffersNoButtons() {
        val adapter = NotificationsAdapter(onClick = {})
        adapter.submit(listOf(decision))
        adapter.setDecisions(emptyList(), null, loaded = true)
        assertThat(adapter.expand("m1")).isAtLeast(0)

        val row = bound(adapter, adapter.positionOf(decision.id))

        assertThat(row.findViewById<TextView>(R.id.tv_decision_post).text.toString())
            .isEqualTo(context.getString(R.string.mod_notice_unavailable))
        assertThat(row.findViewById<View>(R.id.btn_decision_appeal).visibility).isEqualTo(View.GONE)
        assertThat(adapter.expand("m-unknown")).isEqualTo(-1)
    }
}
