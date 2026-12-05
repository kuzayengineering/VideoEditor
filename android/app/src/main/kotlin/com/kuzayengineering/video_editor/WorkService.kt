package com.kuzayengineering.video_editor

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager

/**
 * Keeps long work on the phone going while the app is in the background
 * (reversing a clip, making an editing copy): a foreground service, as the
 * export uses, with a notification showing what is happening. Without it
 * Android may pause or stop the work, or take its video decoder away, once
 * another app is opened.
 */
class WorkService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private val handler = Handler(Looper.getMainLooper())

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        startInForeground()
        if (wakeLock == null) {
            wakeLock = (getSystemService(POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "VideoEditor:work")
                .apply { acquire(3 * 60 * 60 * 1000L) }
        }
        handler.removeCallbacks(tick)
        handler.post(tick)
        return START_NOT_STICKY
    }

    private val tick = object : Runnable {
        override fun run() {
            if (running == 0) {
                stopSelf()
                return
            }
            val p = progress()
            val n = builder().setContentTitle(title)
                .setProgress(100, (p * 100).toInt().coerceIn(0, 100), p <= 0.0)
                .setContentText(if (p > 0) "${(p * 100).toInt()}%" else "")
                .setOngoing(true)
                .build()
            getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, n)
            handler.postDelayed(this, 1000)
        }
    }

    private fun builder(): Notification.Builder {
        if (Build.VERSION.SDK_INT >= 26) {
            val nm = getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(CHANNEL) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(CHANNEL, "Preparing clips", NotificationManager.IMPORTANCE_LOW),
                )
            }
        }
        val open = PendingIntent.getActivity(
            this, 1, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return (if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
        else @Suppress("DEPRECATION") Notification.Builder(this))
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentIntent(open)
            .setOnlyAlertOnce(true)
    }

    private fun startInForeground() {
        val n = builder().setContentTitle(title).setProgress(100, 0, true).setOngoing(true).build()
        if (Build.VERSION.SDK_INT >= 35) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING)
        } else if (Build.VERSION.SDK_INT >= 29) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
    }

    override fun onDestroy() {
        handler.removeCallbacks(tick)
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        if (Build.VERSION.SDK_INT >= 24) stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    companion object {
        private const val NOTIFICATION_ID = 8
        private const val CHANNEL = "work"

        @Volatile private var running = 0
        @Volatile private var title = "Working…"
        @Volatile private var progress: () -> Double = { 0.0 }

        /** Runs [work] (on the calling thread) with the service up. */
        fun <T> keepAlive(
            context: Context,
            what: String,
            progressOf: () -> Double,
            work: () -> T,
        ): T {
            synchronized(this) {
                running++
                title = what
                progress = progressOf
            }
            try {
                val i = Intent(context, WorkService::class.java)
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(i) else context.startService(i)
            } catch (_: Exception) {
                // (Not allowed right now: the work still runs, unprotected.)
            }
            try {
                return work()
            } finally {
                synchronized(this) { running-- }
            }
        }
    }
}
