package com.kuzayengineering.video_editor

import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri

/**
 * Where a video's full frames ("key frames") are. A player shows a full frame
 * at once, but any other frame has to be built up from the full frame before
 * it, which takes a moment in 4K. So while the timeline is being dragged, the
 * preview jumps to the nearest full frame (instant), and to the exact frame
 * when the finger stops.
 */
object SyncFrames {
    private const val KEEP = 6

    /** Open files by source, most recently used last. */
    private val open = object : LinkedHashMap<String, MediaExtractor?>(8, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, MediaExtractor?>): Boolean {
            if (size > KEEP) {
                eldest.value?.release()
                return true
            }
            return false
        }
    }

    private fun extractor(context: Context, source: String): MediaExtractor? {
        if (open.containsKey(source)) return open[source]
        val ex = try {
            MediaExtractor().also { e ->
                e.setDataSource(context, Uri.parse(source), null)
                val track = (0 until e.trackCount).firstOrNull {
                    e.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true
                }
                if (track == null) {
                    e.release()
                    open[source] = null
                    return null
                }
                e.selectTrack(track)
            }
        } catch (_: Exception) {
            null
        }
        open[source] = ex
        return ex
    }

    /**
     * The full frame nearest to [us] (in the file's own time) that is no
     * more than [toleranceUs] away, or [us] itself when there is none.
     */
    @Synchronized
    fun nearest(context: Context, source: String, us: Long, toleranceUs: Long): Long {
        val ex = extractor(context, source) ?: return us
        return try {
            ex.seekTo(us, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val before = ex.sampleTime
            ex.seekTo(us, MediaExtractor.SEEK_TO_NEXT_SYNC)
            val after = ex.sampleTime
            val best = listOf(before, after)
                .filter { it >= 0 && Math.abs(it - us) <= toleranceUs }
                .minByOrNull { Math.abs(it - us) }
            best ?: us
        } catch (_: Exception) {
            us
        }
    }

    @Synchronized
    fun releaseAll() {
        open.values.forEach { it?.release() }
        open.clear()
    }
}
