package com.plantdiseases.app.ui.notifications

import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.os.Bundle
import android.text.InputFilter
import android.view.View
import android.widget.EditText
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.updatePadding
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import androidx.recyclerview.widget.ItemTouchHelper
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.plantdiseases.app.R
import com.plantdiseases.app.data.local.AppDatabase
import com.plantdiseases.app.data.local.changes
import com.plantdiseases.app.data.model.ModNotice
import com.plantdiseases.app.data.repository.ForumNotificationSync
import com.plantdiseases.app.data.repository.ForumRepository
import com.plantdiseases.app.data.repository.NotificationRepository
import com.plantdiseases.app.databinding.ActivityNotificationsBinding
import com.plantdiseases.app.ui.community.forum.ForumUi
import com.plantdiseases.app.ui.community.forum.PostDetailActivity
import com.plantdiseases.app.util.LocaleHelper
import dagger.hilt.android.AndroidEntryPoint
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import javax.inject.Inject

/**
 * Every community reply, care reminder and garden alert the app has ever
 * surfaced, regardless of whether the system notification itself was
 * allowed to post — see [com.plantdiseases.app.util.NotificationCenter] —
 * plus Community answers and moderators' decisions ([ForumNotificationSync]).
 * Unread rows sit under "New", the rest under "Earlier".
 * Tap marks a row read and routes via [NotificationRouter], except a
 * moderator's decision, which opens in place with its post, the member's
 * mute or ban and the Appeal button (a different moderator reviews the
 * appeal; it works once per decision). [intent] with a decision opens on it.
 * Swipe dismisses one row; the overflow menu marks everything read or clears
 * the list.
 */
@AndroidEntryPoint
class NotificationsActivity : AppCompatActivity() {

    private lateinit var binding: ActivityNotificationsBinding
    private lateinit var adapter: NotificationsAdapter

    @Inject
    lateinit var notificationRepository: NotificationRepository

    @Inject
    lateinit var forumSync: ForumNotificationSync

    @Inject
    lateinit var forum: ForumRepository

    @Inject
    lateinit var database: AppDatabase

    /** The decision [intent] asked for, until its row is in the list. */
    private var openDecision: String? = null

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        binding = ActivityNotificationsBinding.inflate(layoutInflater)
        setContentView(binding.root)
        if (savedInstanceState == null) openDecision = intent.getStringExtra(EXTRA_DECISION)

        val listBottomBase = binding.rvNotifications.paddingBottom
        ViewCompat.setOnApplyWindowInsetsListener(binding.root) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            binding.appBar.updatePadding(top = bars.top)
            binding.rvNotifications.updatePadding(bottom = listBottomBase + bars.bottom)
            insets
        }
        binding.toolbar.setNavigationOnClickListener { finish() }
        binding.toolbar.inflateMenu(R.menu.notifications_menu)
        binding.toolbar.setOnMenuItemClickListener { item ->
            when (item.itemId) {
                R.id.action_mark_all_read -> {
                    lifecycleScope.launch { notificationRepository.markAllRead() }
                    true
                }
                R.id.action_clear_all -> {
                    confirmClearAll()
                    true
                }
                else -> false
            }
        }

        adapter = NotificationsAdapter(
            onClick = { item ->
                if (item.type == ForumNotificationSync.TYPE_DECISION) {
                    adapter.toggle(item)
                    lifecycleScope.launch { notificationRepository.markRead(item.id) }
                } else {
                    lifecycleScope.launch { notificationRepository.markRead(item.id) }
                    val target = NotificationRouter.intentFor(this, item.deeplink)
                    startActivity(target ?: Intent(this, com.plantdiseases.app.MainActivity::class.java))
                }
            },
            onAppeal = ::appeal,
            onOpenPost = { postId -> startActivity(PostDetailActivity.intent(this, postId)) },
        )
        // Decisions an earlier sync fetched show at once; onResume refreshes them.
        adapter.setDecisions(forumSync.notices, forumSync.sanction, loaded = forumSync.notices.isNotEmpty())
        binding.rvNotifications.layoutManager = LinearLayoutManager(this)
        binding.rvNotifications.adapter = adapter
        attachSwipeToDismiss()

        // The list follows the notifications table while started: a row
        // recorded, read, dismissed or cleared anywhere (a push, the Community
        // sync below, this screen) re-renders it, and coming back re-reads it.
        // The first emission is the first load.
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                database.changes("notifications").collectLatest { load() }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        // Community events land in the table as they arrive from the server;
        // the collector above shows them.
        lifecycleScope.launch { syncDecisions() }
    }

    private suspend fun syncDecisions() {
        forumSync.sync()
        adapter.setDecisions(forumSync.notices, forumSync.sanction, loaded = true)
    }

    private suspend fun load() {
        val items = notificationRepository.getAll()
        adapter.submit(items)
        binding.rvNotifications.visibility = if (items.isEmpty()) View.GONE else View.VISIBLE
        binding.stateLayout.visibility = if (items.isEmpty()) View.VISIBLE else View.GONE
        openDecision?.let { actionId ->
            val position = adapter.expand(actionId)
            val item = adapter.itemAt(position) ?: return@let
            openDecision = null
            binding.rvNotifications.scrollToPosition(position)
            notificationRepository.markRead(item.id)
        }
    }

    private fun appeal(notice: ModNotice) {
        val input = EditText(this)
        input.hint = getString(R.string.mod_appeal_hint)
        input.filters = arrayOf(InputFilter.LengthFilter(APPEAL_MAX))
        val padding = resources.getDimensionPixelSize(R.dimen.space_lg)
        input.setPadding(padding, padding, padding, padding)
        MaterialAlertDialogBuilder(this)
            .setTitle(R.string.mod_appeal)
            .setMessage(R.string.mod_appeal_message)
            .setView(input)
            .setPositiveButton(R.string.mod_appeal_send) { _, _ ->
                lifecycleScope.launch {
                    forum.appeal(notice.actionId, input.text.toString().trim())
                        .onSuccess {
                            Toast.makeText(this@NotificationsActivity, R.string.mod_appeal_sent, Toast.LENGTH_SHORT).show()
                            syncDecisions()
                        }
                        .onFailure {
                            Toast.makeText(
                                this@NotificationsActivity,
                                ForumUi.errorMessage(this@NotificationsActivity, it),
                                Toast.LENGTH_LONG,
                            ).show()
                        }
                }
            }
            .setNegativeButton(R.string.forum_cancel, null)
            .show()
    }

    private fun confirmClearAll() {
        MaterialAlertDialogBuilder(this)
            .setTitle(R.string.notifications_clear_confirm_title)
            .setMessage(R.string.notifications_clear_confirm_body)
            .setNegativeButton(R.string.cancel, null)
            .setPositiveButton(R.string.notifications_clear_all) { _, _ ->
                lifecycleScope.launch { notificationRepository.clearAll() }
            }
            .show()
    }

    private fun attachSwipeToDismiss() {
        val callback = object : ItemTouchHelper.SimpleCallback(
            0,
            ItemTouchHelper.LEFT or ItemTouchHelper.RIGHT,
        ) {
            override fun onMove(
                recyclerView: RecyclerView,
                viewHolder: RecyclerView.ViewHolder,
                target: RecyclerView.ViewHolder,
            ): Boolean = false

            override fun getSwipeDirs(recyclerView: RecyclerView, viewHolder: RecyclerView.ViewHolder): Int =
                if (adapter.itemAt(viewHolder.bindingAdapterPosition) == null) 0 else super.getSwipeDirs(recyclerView, viewHolder)

            override fun onSwiped(viewHolder: RecyclerView.ViewHolder, direction: Int) {
                val position = viewHolder.bindingAdapterPosition
                val item = adapter.itemAt(position) ?: return
                adapter.removeAt(position)
                lifecycleScope.launch { notificationRepository.delete(item.id) }
                if (adapter.notificationCount() == 0) {
                    binding.rvNotifications.visibility = View.GONE
                    binding.stateLayout.visibility = View.VISIBLE
                }
            }

            override fun onChildDraw(
                c: Canvas,
                recyclerView: RecyclerView,
                viewHolder: RecyclerView.ViewHolder,
                dX: Float,
                dY: Float,
                actionState: Int,
                isCurrentlyActive: Boolean,
            ) {
                viewHolder.itemView.alpha = 1f - (Math.abs(dX) / viewHolder.itemView.width.coerceAtLeast(1))
                super.onChildDraw(c, recyclerView, viewHolder, dX, dY, actionState, isCurrentlyActive)
            }
        }
        ItemTouchHelper(callback).attachToRecyclerView(binding.rvNotifications)
    }

    companion object {
        private const val EXTRA_DECISION = "decision"
        private const val APPEAL_MAX = 500

        /** The notification centre; with [decisionId], open on that decision. */
        fun intent(context: Context, decisionId: String? = null): Intent =
            Intent(context, NotificationsActivity::class.java).putExtra(EXTRA_DECISION, decisionId)
    }
}
