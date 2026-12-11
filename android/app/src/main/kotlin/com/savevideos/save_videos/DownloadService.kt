package com.savevideos.save_videos

import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper

/**
 * Keeps the app process alive (as a foreground service) while the
 * [JobManager] queue has work, and keeps its notification up to date.
 */
class DownloadService : Service() {
    companion object {
        const val ACTION_PAUSE_ALL = "com.savevideos.save_videos.PAUSE_ALL"
        @Volatile var running = false

        fun ensureRunning(ctx: Context) {
            if (running) return
            val i = Intent(ctx, DownloadService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) ctx.startForegroundService(i) else ctx.startService(i)
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private var updateQueued = false
    private val listener: () -> Unit = { queueUpdate() }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = true
        Notifier.ensureChannels(this)
        JobManager.init(this)
        JobManager.listeners.add(listener)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Must go foreground promptly after startForegroundService.
        val n = Notifier.summary(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(Notifier.FOREGROUND_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(Notifier.FOREGROUND_ID, n)
        }
        if (intent?.action == ACTION_PAUSE_ALL) JobManager.pauseAll()
        queueUpdate()
        return START_NOT_STICKY
    }

    /** Coalesce frequent progress events into ~2 notification updates per second. */
    private fun queueUpdate() {
        if (updateQueued) return
        updateQueued = true
        main.postDelayed({
            updateQueued = false
            if (!JobManager.hasActive()) {
                stopNow()
            } else {
                getSystemService(NotificationManager::class.java)
                    .notify(Notifier.FOREGROUND_ID, Notifier.summary(this))
            }
        }, 500)
    }

    private fun stopNow() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    override fun onDestroy() {
        running = false
        JobManager.listeners.remove(listener)
        super.onDestroy()
    }
}
