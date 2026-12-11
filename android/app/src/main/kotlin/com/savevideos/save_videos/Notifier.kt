package com.savevideos.save_videos

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import java.util.concurrent.atomic.AtomicInteger

/** All notifications: the ongoing queue summary and per-download results. */
object Notifier {
    const val CH_PROGRESS = "downloads"
    const val CH_DONE = "downloads_done"
    const val FOREGROUND_ID = 1
    private val ids = AtomicInteger(100)

    fun ensureChannels(ctx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CH_PROGRESS, "Downloading", NotificationManager.IMPORTANCE_LOW))
        nm.createNotificationChannel(NotificationChannel(CH_DONE, "Finished downloads", NotificationManager.IMPORTANCE_DEFAULT))
    }

    private fun builder(ctx: Context, channel: String): Notification.Builder =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(ctx, channel)
        else @Suppress("DEPRECATION") Notification.Builder(ctx)

    private fun openDownloadsTab(ctx: Context): PendingIntent = PendingIntent.getActivity(
        ctx, 1,
        Intent(ctx, MainActivity::class.java)
            .putExtra("tab", "downloads")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
    )

    /** The ongoing notification while anything is queued or downloading. */
    fun summary(ctx: Context): Notification {
        val active = JobManager.activeJobs()
        val running = active.filter { it.state == "running" || it.state == "saving" }
        val waitingWifi = active.count { it.state == "waiting_wifi" }
        val queued = active.count { it.state == "queued" }

        val (title, text, percent) = when {
            running.size == 1 -> {
                val j = running[0]
                val t = when {
                    j.state == "saving" -> "Saving…"
                    j.progress >= 100f -> if (j.audio) "Converting audio…" else "Merging…"
                    j.eta > 0 -> "${j.progress.toInt()}% · about ${eta(j.eta)} left"
                    else -> "${j.progress.toInt()}%"
                }
                Triple(j.title, if (queued > 0) "$t · $queued queued" else t, j.progress.toInt())
            }
            running.size > 1 -> Triple(
                "Downloading ${running.size} videos",
                if (queued > 0) "$queued more queued" else "Tap to see progress",
                running.map { it.progress }.average().toInt(),
            )
            waitingWifi > 0 -> Triple("Waiting for Wi-Fi", "$waitingWifi download(s) will start on Wi-Fi", -1)
            else -> Triple("Starting download…", "", -1)
        }

        val pauseAll = PendingIntent.getService(
            ctx, 2, Intent(ctx, DownloadService::class.java).setAction(DownloadService.ACTION_PAUSE_ALL),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        return builder(ctx, CH_PROGRESS)
            .setSmallIcon(R.drawable.ic_stat_download)
            .setContentTitle(title)
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setProgress(100, percent.coerceIn(0, 100), percent < 0)
            .setContentIntent(openDownloadsTab(ctx))
            .addAction(Notification.Action.Builder(null, "Pause all", pauseAll).build())
            .build()
    }

    fun done(ctx: Context, job: Job) {
        val tap = Intent(Intent.ACTION_VIEW)
            .setDataAndType(Uri.parse(job.resultUri), job.resultMime)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        val id = ids.incrementAndGet()
        val pi = PendingIntent.getActivity(ctx, id, tap, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        post(ctx, id, builder(ctx, CH_DONE)
            .setSmallIcon(R.drawable.ic_stat_done)
            .setContentTitle(job.title)
            .setContentText("Saved · tap to play")
            .setContentIntent(pi)
            .setAutoCancel(true)
            .build())
    }

    fun failed(ctx: Context, job: Job) {
        val id = ids.incrementAndGet()
        post(ctx, id, builder(ctx, CH_DONE)
            .setSmallIcon(android.R.drawable.stat_notify_error)
            .setContentTitle(job.title)
            .setContentText(job.error ?: "Download failed")
            .setContentIntent(openDownloadsTab(ctx))
            .setAutoCancel(true)
            .build())
    }

    private fun post(ctx: Context, id: Int, n: Notification) {
        try {
            ctx.getSystemService(NotificationManager::class.java).notify(id, n)
        } catch (_: SecurityException) {
            // Notification permission denied: the download still happened.
        }
    }

    private fun eta(s: Long) = if (s < 60) "${s}s" else "${s / 60}m ${s % 60}s"
}
