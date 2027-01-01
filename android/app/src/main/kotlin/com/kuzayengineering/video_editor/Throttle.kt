package com.kuzayengineering.video_editor

import android.app.ActivityManager
import android.content.Context
import android.os.PowerManager
import android.os.Process
import java.util.concurrent.ThreadFactory

/**
 * Keeps the app from taking over the phone.
 *
 * Android doesn't let an app cap its own share of the processor or memory,
 * so instead: the app's background work runs at background priority (the
 * phone gives everything else, this app's screen included, first turn),
 * the people-finding models use at most two processor cores, and optional
 * work (smooth-preview copies) waits while the phone is hot or short of
 * memory.
 */
object Throttle {
    /** Cores any one model may use: a quarter of them, one or two. */
    val modelThreads: Int = (Runtime.getRuntime().availableProcessors() / 4).coerceIn(1, 2)

    /** Threads that run at background priority. */
    fun threads(name: String): ThreadFactory = ThreadFactory { r ->
        Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
            r.run()
        }, name)
    }

    /** The app is out of sight (another app, the home screen, the screen
     * off). Optional work (preview copies) waits until it's back: Android
     * closes apps that use the video encoder while nobody sees them. */
    @Volatile var away = false

    /** The phone is warm enough that it starts slowing itself down. */
    @Volatile var hot = false
        private set

    private var watching = false
    private var onCool: (() -> Unit)? = null

    /** Starts following the phone's temperature (once). [cooled] runs when
     * it's no longer hot, so waiting work can start. */
    fun watch(context: Context, cooled: () -> Unit) {
        onCool = cooled
        if (watching) return
        watching = true
        val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
        try {
            hot = pm.currentThermalStatus >= PowerManager.THERMAL_STATUS_MODERATE
            pm.addThermalStatusListener { status ->
                val was = hot
                hot = status >= PowerManager.THERMAL_STATUS_MODERATE
                if (was && !hot) onCool?.invoke()
            }
        } catch (_: Throwable) {
        }
    }

    /** Less than a third of the phone's memory free (or Android says it's low). */
    fun lowMemory(context: Context): Boolean = try {
        val info = ActivityManager.MemoryInfo()
        (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(info)
        info.lowMemory || info.availMem < info.totalMem / 3
    } catch (_: Throwable) {
        false
    }

    /**
     * Stops a Media3 [thread] once its Transformer can no longer need it.
     * A Transformer that is stopped (or stalls and then gives up) still
     * reports back on this thread, and Media3 crashes the app if the thread
     * is already gone, so it is given half a minute first.
     */
    fun retireLater(thread: android.os.HandlerThread) {
        android.os.Handler(thread.looper).postDelayed({ thread.quitSafely() }, 30_000)
    }
}
