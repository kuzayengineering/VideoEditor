package com.kuzayengineering.video_editor

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.net.Uri
import android.util.Log
import java.io.File
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Videos saved for streaming (downloads, some apps' exports) are "fragmented"
 * MP4s: many small pieces with no index of where each frame is. Players can
 * play them straight through, but jumping to an exact frame is slow or
 * impossible, so the editor's preview showed wrong frames, stalled and
 * couldn't step. Such files get a one-time editing copy: the same picture
 * and sound data, unchanged (not re-compressed), repackaged as an ordinary
 * MP4 with an index.
 */
object Seekable {
    @Volatile var progress = 0.0
        private set

    /** True when [source] is a fragmented (streaming) MP4. */
    fun isFragmented(context: Context, source: String): Boolean {
        val uri = Uri.parse(source)
        val pfd = try {
            context.contentResolver.openFileDescriptor(uri, "r")
        } catch (e: Exception) {
            if (uri.scheme == null || uri.scheme == "file") {
                android.os.ParcelFileDescriptor.open(
                    File(uri.path ?: source),
                    android.os.ParcelFileDescriptor.MODE_READ_ONLY,
                )
            } else {
                null
            }
        } ?: return false
        pfd.use {
            FileInputStream(it.fileDescriptor).channel.use { ch ->
                val size = ch.size()
                var pos = 0L
                val head = ByteBuffer.allocate(16).order(ByteOrder.BIG_ENDIAN)
                var boxes = 0
                while (pos + 8 <= size && boxes++ < 10_000) {
                    head.clear()
                    head.limit(8)
                    ch.position(pos)
                    if (ch.read(head) < 8) break
                    head.flip()
                    var boxSize = head.int.toLong() and 0xffffffffL
                    val type = ByteArray(4).also { head.get(it) }.toString(Charsets.ISO_8859_1)
                    var headerLen = 8L
                    if (boxSize == 1L) {
                        head.clear()
                        head.limit(8)
                        if (ch.read(head) < 8) break
                        head.flip()
                        boxSize = head.long
                        headerLen = 16
                    } else if (boxSize == 0L) {
                        boxSize = size - pos
                    }
                    if (boxSize < headerLen) break
                    when (type) {
                        "moof", "sidx" -> return true
                        "moov" -> if (boxSize < 64L * 1024 * 1024) {
                            // A movie header that says pieces follow ("mvex").
                            val body = ByteBuffer.allocate((boxSize - headerLen).toInt())
                            ch.position(pos + headerLen)
                            while (body.hasRemaining() && ch.read(body) > 0) {}
                            if (contains(body.array(), "mvex")) return true
                        }
                    }
                    pos += boxSize
                }
            }
        }
        return false
    }

    private fun contains(bytes: ByteArray, tag: String): Boolean {
        val t = tag.toByteArray(Charsets.ISO_8859_1)
        outer@ for (i in 0..bytes.size - t.size) {
            for (j in t.indices) if (bytes[i + j] != t[j]) continue@outer
            return true
        }
        return false
    }

    /** Writes the editing copy of [source] to [output] (picture and sound
     * copied as they are). */
    fun copy(context: Context, source: String, output: String) {
        progress = 0.0
        val uri = Uri.parse(source)
        val out = File(output)
        val part = File("$output.part")
        part.delete()
        val rotation = try {
            MediaMetadataRetriever().let { r ->
                try {
                    r.setDataSource(context, uri)
                    r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
                } finally {
                    r.release()
                }
            }
        } catch (e: Exception) {
            0
        }
        val ex = MediaExtractor()
        ex.setDataSource(context, uri, null)
        val muxer = MediaMuxer(part.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        try {
            val map = HashMap<Int, Int>()
            var durationUs = 1L
            var maxInput = 1 shl 20
            for (i in 0 until ex.trackCount) {
                val f = ex.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                if (!mime.startsWith("video/") && !mime.startsWith("audio/")) continue
                try {
                    map[i] = muxer.addTrack(f)
                    ex.selectTrack(i)
                    if (f.containsKey(MediaFormat.KEY_DURATION)) {
                        durationUs = maxOf(durationUs, f.getLong(MediaFormat.KEY_DURATION))
                    }
                    if (f.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                        maxInput = maxOf(maxInput, f.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE))
                    }
                } catch (e: Exception) {
                    // A kind of sound MP4 can't hold: left out.
                    Log.w("Seekable", "track $i ($mime) left out", e)
                }
            }
            if (map.values.isEmpty()) throw IllegalStateException("Nothing in the file could be copied.")
            if (rotation != 0) muxer.setOrientationHint(rotation)
            muxer.start()
            var buf = ByteBuffer.allocateDirect(maxInput)
            val info = MediaCodec.BufferInfo()
            while (true) {
                val track = ex.sampleTrackIndex
                if (track < 0) break
                val size = try {
                    ex.readSampleData(buf, 0)
                } catch (e: IllegalArgumentException) {
                    // A bigger frame than the file announced.
                    buf = ByteBuffer.allocateDirect(buf.capacity() * 2)
                    continue
                }
                if (size < 0) break
                val to = map[track]
                if (to != null) {
                    val time = ex.sampleTime
                    val flags = if (ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) {
                        MediaCodec.BUFFER_FLAG_KEY_FRAME
                    } else {
                        0
                    }
                    info.set(0, size, maxOf(0L, time), flags)
                    muxer.writeSampleData(to, buf, info)
                    progress = (time.toDouble() / durationUs).coerceIn(0.0, 0.99)
                }
                ex.advance()
            }
            muxer.stop()
        } finally {
            try {
                muxer.release()
            } catch (_: Exception) {
            }
            ex.release()
        }
        if (!part.renameTo(out)) throw IllegalStateException("Could not save the editing copy.")
        progress = 1.0
    }
}
