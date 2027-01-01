package com.kuzayengineering.video_editor

import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.media3.effect.ScaleAndRotateTransformation
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * Smaller copies of the videos for the editor's preview only, so dragging
 * the timeline keeps up with the finger: 720 pixels on the short side
 * (about the preview's own size on a phone held upright) with a full frame
 * every quarter second, so any frame is found almost at once. HDR stays
 * HDR, the sound is kept and the timing is the same as the original. The
 * export always uses the original files.
 *
 * Made one at a time in the background, kept in the app's cache (the
 * phone may clear them when space is short; they're made again when
 * needed).
 */
object PreviewCopies {
    /** Turned off in Settings: the preview uses the original files. */
    @Volatile var enabled = true

    /**
     * Called (on the main thread) once every copy asked for is done, with
     * the sources that got one: the preview then switches to them all at
     * once (each switch reloads the picture, which shows as a flicker).
     */
    var onReady: ((sources: Set<String>) -> Unit)? = null

    /** Copies made since [onReady] was last called. */
    private val fresh = HashSet<String>()

    private const val SHORT_SIDE = 720
    private val main = Handler(Looper.getMainLooper())
    private val work = Executors.newSingleThreadExecutor { r ->
        Thread(r, "preview-copies").apply { priority = Thread.MIN_PRIORITY }
    }

    /** Copies ready, by source. */
    private val ready = HashMap<String, String>()
    /** Sources that need no copy (already small) or couldn't be copied. */
    private val skip = HashSet<String>()
    private val waiting = LinkedHashSet<String>()
    @Volatile private var running: String? = null

    /** The preview is playing: no copy is made meanwhile (one being made
     * stops, and starts again a few seconds after playing stops). */
    @Volatile private var playing = false
    private var appContext: Context? = null
    private val resume = Runnable {
        appContext?.let { synchronized(this) { startNext(it) } }
    }

    /** Other video work running (reversing): copies wait for it. */
    private val holds = java.util.concurrent.atomic.AtomicInteger(0)

    /** Runs [work] with no copy being made meanwhile (they share the
     * phone's video decoder and encoder). */
    fun <T> holdWhile(work: () -> T): T {
        holds.incrementAndGet()
        try {
            // A copy being made stops at its next frame: give it a moment
            // to let go of the decoder and encoder.
            val until = System.currentTimeMillis() + 5000
            while (running != null && System.currentTimeMillis() < until) Thread.sleep(100)
            return work()
        } finally {
            if (holds.decrementAndGet() == 0) {
                main.removeCallbacks(resume)
                main.postDelayed(resume, 3000)
            }
        }
    }

    /** Starts waiting copies a few seconds from now (e.g. it cooled down). */
    fun resumeLater() {
        main.removeCallbacks(resume)
        main.postDelayed(resume, 3000)
    }

    fun setPlaying(on: Boolean) {
        if (playing == on) return
        playing = on
        main.removeCallbacks(resume)
        if (!on) main.postDelayed(resume, 3000)
    }
    @Volatile private var progress = 0.0

    private fun dir(context: Context) = File(context.cacheDir, "preview-copies").apply { mkdirs() }

    private fun fileFor(context: Context, source: String): File {
        val hash = MessageDigest.getInstance("SHA-1").digest(source.toByteArray())
            .joinToString("") { "%02x".format(it) }
        return File(dir(context), "$hash.mp4")
    }

    /** The copy to preview [source] with, if one is ready (and wanted). */
    @Synchronized
    fun copyOf(context: Context, source: String): String? {
        if (!enabled) return null
        ready[source]?.let { return it }
        if (source in skip) return null
        val f = fileFor(context, source)
        if (f.exists()) {
            ready[source] = f.path
            return f.path
        }
        return null
    }

    /** Asks for copies of these sources (the ones without one are queued). */
    @Synchronized
    fun want(context: Context, sources: Collection<String>) {
        if (!enabled) return
        appContext = context.applicationContext
        for (s in sources) {
            if (s in ready || s in skip || s == running) continue
            if (fileFor(context, s).exists()) continue
            waiting.add(s)
        }
        startNext(context.applicationContext)
    }

    /** "Making smooth-preview copies… 40 % (2 more)", or null when idle. */
    @Synchronized
    fun statusText(): String? {
        if (running == null) return null
        val pct = (progress * 100).toInt()
        val more = waiting.size
        return "Making smooth-preview copy… $pct %" + if (more > 0) " ($more more)" else ""
    }

    /** Bytes used by the copies. */
    fun bytesUsed(context: Context): Long =
        dir(context).listFiles()?.sumOf { it.length() } ?: 0L

    /** Deletes every copy (they're made again when needed, if turned on). */
    @Synchronized
    fun deleteAll(context: Context) {
        waiting.clear()
        ready.clear()
        dir(context).listFiles()?.forEach { if (it.path != runningPart) it.delete() }
    }

    @Volatile private var runningPart: String? = null

    /** Being made, but deleted meanwhile: thrown away when done. */
    private val discard = HashSet<String>()

    /** Deletes the copies of these sources only (a secure project's, when
     * it closes); other projects keep theirs. */
    @Synchronized
    fun deleteFor(context: Context, sources: Collection<String>) {
        for (s in sources) {
            waiting.remove(s)
            ready.remove(s)
            skip.remove(s)
            if (s == running) discard.add(s) else fileFor(context, s).delete()
        }
    }

    @Synchronized
    private fun startNext(context: Context) {
        if (running != null || !enabled || playing || holds.get() > 0) return
        // Optional work: not while the phone is hot or short of memory
        // (tried again when it cools down, or the next time it's asked for).
        if (Throttle.hot || Throttle.away || Throttle.lowMemory(context)) return
        val next = waiting.firstOrNull() ?: return
        waiting.remove(next)
        running = next
        progress = 0.0
        work.execute {
            var made: String? = null
            var stopped = false
            try {
                made = make(context, next)
            } catch (e: java.util.concurrent.CancellationException) {
                stopped = true // turned off: made later if turned on again
            } catch (t: Throwable) {
                Log.w("PreviewCopies", "No preview copy of $next", t)
            }
            synchronized(this) {
                running = null
                runningPart = null
                if (discard.remove(next)) {
                    made?.let { File(it).delete() }
                    made = null
                    stopped = true
                    waiting.remove(next)
                }
                if (made != null) {
                    ready[next] = made
                    fresh.add(next)
                } else if (!stopped) {
                    skip.add(next)
                } else if (enabled) {
                    // Stopped for playing: first in line again.
                    val rest = waiting.toList()
                    waiting.clear()
                    waiting.add(next)
                    waiting.addAll(rest)
                }
                startNext(context)
                if (running == null && waiting.isEmpty() && fresh.isNotEmpty()) {
                    val done = HashSet(fresh)
                    fresh.clear()
                    main.post { onReady?.invoke(done) }
                }
            }
        }
    }

    /** Makes the copy, or returns null when the video is already small. */
    private fun make(context: Context, source: String): String? {
        var width = 0
        var height = 0
        var fps = 30f
        var hdr = false
        val ex = MediaExtractor()
        try {
            ex.setDataSource(context, Uri.parse(source), null)
            for (i in 0 until ex.trackCount) {
                val f = ex.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("video/") != true) continue
                width = f.getInteger(MediaFormat.KEY_WIDTH)
                height = f.getInteger(MediaFormat.KEY_HEIGHT)
                if (f.containsKey(MediaFormat.KEY_FRAME_RATE)) {
                    fps = f.getNumber(MediaFormat.KEY_FRAME_RATE)?.toFloat() ?: 30f
                }
                if (f.containsKey(MediaFormat.KEY_COLOR_TRANSFER)) {
                    val t = f.getInteger(MediaFormat.KEY_COLOR_TRANSFER)
                    hdr = t == MediaFormat.COLOR_TRANSFER_HLG || t == MediaFormat.COLOR_TRANSFER_ST2084
                }
                break
            }
        } finally {
            ex.release()
        }
        if (width <= 0 || height <= 0) return null
        val short = minOf(width, height)
        // Worth a copy only when finding an exact frame is heavy: the work
        // is about the picture size × the frames between full frames. A
        // 720p or 1080p 30 fps video is quick enough as it is; 1080p at
        // 60 fps and 4K get a copy.
        val gap = Seekable.keyFrameGapUs(context, source).coerceAtLeast(500_000L)
        val work = width.toDouble() * height * fps * (gap / 1e6)
        if (work < 100e6) return null
        val scale = minOf(1f, SHORT_SIDE.toFloat() / short)
        val pixels = (width * scale) * (height * scale)
        // Plenty for a small picture (about 3 Mb/s at 720p, 30 fps).
        val rate = (pixels * fps * 0.11f).toInt().coerceIn(1_000_000, 20_000_000)
        val out = fileFor(context, source)
        val part = File(out.path + ".part.mp4")
        runningPart = part.path
        val effects = if (scale < 1f) {
            listOf(ScaleAndRotateTransformation.Builder().setScale(scale, scale).build())
        } else {
            emptyList()
        }
        fun attempt(reencodeAudio: Boolean) = Seekable.transform(
            context, source, part, 0, -1, rate, hdr, reencodeAudio,
            iFrameSeconds = 0.25f,
            videoEffects = effects,
            onProgress = { progress = it },
            isCancelled = { !enabled || playing || holds.get() > 0 || Throttle.hot || Throttle.away },
        )
        try {
            attempt(false)
        } catch (e: java.util.concurrent.CancellationException) {
            throw e
        } catch (e: Throwable) {
            // Some downloads' sound can't be copied as it is.
            progress = 0.0
            attempt(true)
        }
        if (!part.renameTo(out)) {
            part.delete()
            return null
        }
        return out.path
    }
}
