package com.plantdiseases.app.util.usage

import android.app.Activity
import android.app.Application
import android.os.Bundle
import android.os.SystemClock

/**
 * Decides what counts as an app start for the usage report: the first
 * activity of a process becoming visible, and coming back to the foreground
 * after at least [backgroundThresholdMs] with no visible activity. A process
 * started only for a worker or a push message shows no activity and counts
 * nothing. Main thread only; times are a monotonic clock in milliseconds.
 */
class AppStartCounter(
    private val backgroundThresholdMs: Long = BACKGROUND_RESTART_MS,
    private val onAppStart: () -> Unit,
) {
    private var startedActivities = 0
    private var processStartCounted = false
    private var backgroundSinceMs: Long? = null

    fun activityStarted(nowMs: Long) {
        startedActivities += 1
        if (startedActivities != 1) return
        val since = backgroundSinceMs
        backgroundSinceMs = null
        val isStart = !processStartCounted || (since != null && nowMs - since >= backgroundThresholdMs)
        processStartCounted = true
        if (isStart) onAppStart()
    }

    fun activityStopped(nowMs: Long) {
        if (startedActivities == 0) return
        startedActivities -= 1
        // A configuration change stops the old activity before the new one
        // starts; that short gap is far below the threshold and counts nothing.
        if (startedActivities == 0) backgroundSinceMs = nowMs
    }

    companion object {
        /** Back in the foreground after this long counts as a new start. */
        const val BACKGROUND_RESTART_MS = 30L * 60 * 1000
    }
}

/** Feeds activity visibility into an [AppStartCounter]. Registered once in
 *  the Application; needs no extra lifecycle dependency. */
class AppStartTracker(
    private val counter: AppStartCounter,
    private val elapsedRealtimeMs: () -> Long = SystemClock::elapsedRealtime,
) : Application.ActivityLifecycleCallbacks {

    override fun onActivityStarted(activity: Activity) = counter.activityStarted(elapsedRealtimeMs())

    override fun onActivityStopped(activity: Activity) = counter.activityStopped(elapsedRealtimeMs())

    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit

    override fun onActivityResumed(activity: Activity) = Unit

    override fun onActivityPaused(activity: Activity) = Unit

    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit

    override fun onActivityDestroyed(activity: Activity) = Unit
}
