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
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import androidx.media3.common.C
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.MimeTypes
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings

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

    /** Asked to stop (the Cancel button): the copy being made is dropped. */
    @Volatile var cancelled = false

    private fun checkCancel() {
        if (cancelled) throw java.util.concurrent.CancellationException("Cancelled")
    }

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
        if (File(output).exists()) return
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
                checkCancel()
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

    /** The video's picture track: (extractor, track) or null. */
    private fun videoTrack(context: Context, source: String): Pair<MediaExtractor, Int>? {
        val ex = MediaExtractor()
        ex.setDataSource(context, Uri.parse(source), null)
        for (i in 0 until ex.trackCount) {
            if (ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true) {
                ex.selectTrack(i)
                return ex to i
            }
        }
        ex.release()
        return null
    }

    /**
     * The longest time found between full frames ("key frames"), sampled at
     * a dozen points through the file. Jumping to a frame means rebuilding
     * everything since the last full frame, so far-apart ones make the
     * preview slow, stuck or wrong.
     */
    fun keyFrameGapUs(context: Context, source: String): Long {
        val (ex, track) = videoTrack(context, source) ?: return 0
        try {
            val f = ex.getTrackFormat(track)
            val dur = if (f.containsKey(MediaFormat.KEY_DURATION)) f.getLong(MediaFormat.KEY_DURATION) else 0L
            if (dur <= 0) return 0
            var gap = 0L
            for (k in 1..12) {
                val t = dur * k / 13
                ex.seekTo(t, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                val s = ex.sampleTime
                if (s >= 0) gap = maxOf(gap, t - s)
            }
            return gap
        } finally {
            ex.release()
        }
    }

    /** How the file is built, in words (to read or copy). */
    fun report(context: Context, source: String): String {
        val out = StringBuilder()
        try {
            out.append("Layout: ")
            val uri = Uri.parse(source)
            context.contentResolver.openFileDescriptor(uri, "r")?.use { pfd ->
                FileInputStream(pfd.fileDescriptor).channel.use { ch ->
                    val size = ch.size()
                    out.append("${size / 1_000_000} MB; boxes ")
                    var pos = 0L
                    val head = ByteBuffer.allocate(16).order(ByteOrder.BIG_ENDIAN)
                    val seen = mutableListOf<String>()
                    var n = 0
                    while (pos + 8 <= size && n++ < 5000) {
                        head.clear(); head.limit(8); ch.position(pos)
                        if (ch.read(head) < 8) break
                        head.flip()
                        var bs = head.int.toLong() and 0xffffffffL
                        val type = ByteArray(4).also { head.get(it) }.toString(Charsets.ISO_8859_1)
                        var hl = 8L
                        if (bs == 1L) {
                            head.clear(); head.limit(8)
                            if (ch.read(head) < 8) break
                            head.flip(); bs = head.long; hl = 16
                        } else if (bs == 0L) bs = size - pos
                        if (bs < hl) break
                        if (seen.isEmpty() || !seen.last().startsWith(type)) seen += type else seen[seen.size - 1] = "$type…"
                        pos += bs
                    }
                    out.append(seen.take(30).joinToString(" "))
                }
            }
            out.append("\nFragmented (streaming): ${isFragmented(context, source)}\n")
            val ex = MediaExtractor()
            ex.setDataSource(context, uri, null)
            for (i in 0 until ex.trackCount) {
                val f = ex.getTrackFormat(i)
                out.append("Track $i: ${f.getString(MediaFormat.KEY_MIME)}")
                if (f.containsKey(MediaFormat.KEY_WIDTH)) out.append(" ${f.getInteger(MediaFormat.KEY_WIDTH)}x${f.getInteger(MediaFormat.KEY_HEIGHT)}")
                if (f.containsKey(MediaFormat.KEY_FRAME_RATE)) out.append(" ${f.getNumber(MediaFormat.KEY_FRAME_RATE)} fps")
                if (f.containsKey(MediaFormat.KEY_BIT_RATE)) out.append(" ${f.getInteger(MediaFormat.KEY_BIT_RATE) / 1000} kb/s")
                if (f.containsKey(MediaFormat.KEY_DURATION)) out.append(" ${f.getLong(MediaFormat.KEY_DURATION) / 1_000_000} s")
                out.append('\n')
            }
            ex.release()
            // The first 30 seconds of pictures: how often full frames come.
            videoTrack(context, source)?.let { (vx, _) ->
                try {
                    val keys = mutableListOf<Long>()
                    var frames = 0
                    while (vx.sampleTrackIndex >= 0 && vx.sampleTime <= 30_000_000 && frames < 5000) {
                        frames++
                        if (vx.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) keys += vx.sampleTime
                        if (!vx.advance()) break
                    }
                    out.append("First 30 s: $frames frames, ${keys.size} full frames at ")
                    out.append(keys.take(12).joinToString(", ") { String.format(java.util.Locale.US, "%.2f s", it / 1e6) })
                    out.append('\n')
                } finally {
                    vx.release()
                }
            }
            out.append("Longest gap between full frames (sampled): ")
            out.append(String.format(java.util.Locale.US, "%.1f s", keyFrameGapUs(context, source) / 1e6))
        } catch (e: Throwable) {
            out.append("\n(Could not read further: ${e.javaClass.simpleName}: ${e.message})")
        }
        return out.toString()
    }

    /**
     * An editing copy with a full frame every second, for videos whose full
     * frames are far apart. Re-compressed at a generous data rate (the
     * file's own, or more), so the quality loss is very small.
     */
    fun reencode(
        context: Context,
        source: String,
        output: String,
        startUs: Long = 0,
        endUs: Long = -1,
    ) {
        if (File(output).exists()) return
        progress = 0.0
        val out = File(output)
        val part = File("$output.part.mp4")
        part.delete()
        var bitrate = 0
        var hdr = false
        var pixels = 1280 * 720
        var fps = 30f
        val probe = MediaExtractor()
        try {
            probe.setDataSource(context, Uri.parse(source), null)
            for (i in 0 until probe.trackCount) {
                val f = probe.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("video/") != true) continue
                if (f.containsKey(MediaFormat.KEY_BIT_RATE)) bitrate = f.getInteger(MediaFormat.KEY_BIT_RATE)
                if (f.containsKey(MediaFormat.KEY_WIDTH)) pixels = f.getInteger(MediaFormat.KEY_WIDTH) * f.getInteger(MediaFormat.KEY_HEIGHT)
                if (f.containsKey(MediaFormat.KEY_FRAME_RATE)) fps = f.getNumber(MediaFormat.KEY_FRAME_RATE)?.toFloat() ?: 30f
                if (f.containsKey(MediaFormat.KEY_COLOR_TRANSFER)) {
                    val t = f.getInteger(MediaFormat.KEY_COLOR_TRANSFER)
                    hdr = t == MediaFormat.COLOR_TRANSFER_HLG || t == MediaFormat.COLOR_TRANSFER_ST2084
                }
            }
        } finally {
            probe.release()
        }
        // Generous: 1.5 × the file's own rate, and at least a high-quality
        // rate for its size (about 10 Mb/s for 720p at 30 fps).
        val floor = (pixels * fps * 0.36f).toInt()
        val rate = maxOf(floor, (bitrate * 1.5).toInt()).coerceAtMost(150_000_000)
        // Normally the sound is copied as it is. Some downloaded files'
        // sound can't be written that way ("muxer error"), so on a failure
        // it is tried once more with the sound re-encoded too.
        val firstTry = runCatching {
            transform(context, source, part, startUs, endUs, rate, hdr, reencodeAudio = false)
        }.exceptionOrNull()
        if (firstTry is java.util.concurrent.CancellationException) throw firstTry
        if (firstTry != null) {
            Log.w("Seekable", "Editing copy failed, trying with the sound re-encoded", firstTry)
            progress = 0.0
            val secondTry = runCatching {
                transform(context, source, part, startUs, endUs, rate, hdr, reencodeAudio = true)
            }.exceptionOrNull()
            if (secondTry is java.util.concurrent.CancellationException) throw secondTry
            if (secondTry != null) {
                throw IllegalStateException(
                    "The editing copy could not be made: ${describe(secondTry)}" +
                        " (first try: ${describe(firstTry)})",
                    secondTry,
                )
            }
        }
        if (!part.renameTo(out)) throw IllegalStateException("Could not save the editing copy.")
        progress = 1.0
    }

    /**
     * One attempt at a re-encoded copy, written to [part]. Also used for the
     * smaller preview copies (see PreviewCopies), with their own progress
     * and stop.
     */
    internal fun transform(
        context: Context,
        source: String,
        part: File,
        startUs: Long,
        endUs: Long,
        rate: Int,
        hdr: Boolean,
        reencodeAudio: Boolean,
        iFrameSeconds: Float = 1f,
        videoEffects: List<Effect> = emptyList(),
        onProgress: (Double) -> Unit = { progress = it },
        isCancelled: () -> Boolean = { cancelled },
    ) {
        part.delete()
        val thread = android.os.HandlerThread(
            "editing-copy", android.os.Process.THREAD_PRIORITY_BACKGROUND,
        ).apply { start() }
        val handler = android.os.Handler(thread.looper)
        val done = CountDownLatch(1)
        var failure: Throwable? = null
        var transformer: Transformer? = null
        handler.post {
            try {
                val encoders = DefaultEncoderFactory.Builder(context)
                    .setRequestedVideoEncoderSettings(
                        VideoEncoderSettings.Builder()
                            .setBitrate(rate)
                            .setiFrameIntervalSeconds(iFrameSeconds)
                            .build()
                    )
                    .setEnableFallback(true)
                    .build()
                val t = Transformer.Builder(context)
                    .setLooper(thread.looper)
                    .setVideoMimeType(if (hdr) MimeTypes.VIDEO_H265 else MimeTypes.VIDEO_H264)
                    .apply { if (reencodeAudio) setAudioMimeType(MimeTypes.AUDIO_AAC) }
                    .setEncoderFactory(encoders)
                    .addListener(object : Transformer.Listener {
                        override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                            done.countDown()
                        }

                        override fun onError(
                            composition: Composition,
                            exportResult: ExportResult,
                            exportException: ExportException,
                        ) {
                            failure = exportException
                            done.countDown()
                        }
                    })
                    .build()
                transformer = t
                // Only the part the project uses (with room to trim).
                val media = MediaItem.Builder().setUri(Uri.parse(source)).apply {
                    if (startUs > 0 || endUs > 0) {
                        setClippingConfiguration(
                            MediaItem.ClippingConfiguration.Builder()
                                .setStartPositionMs(startUs / 1000)
                                .apply { if (endUs > 0) setEndPositionMs(endUs / 1000) }
                                .build()
                        )
                    }
                }.build()
                val item = EditedMediaItem.Builder(media).apply {
                    // Any sound step makes it re-encode the sound.
                    val audio: List<AudioProcessor> =
                        if (reencodeAudio) listOf(PassThroughAudio()) else emptyList()
                    if (audio.isNotEmpty() || videoEffects.isNotEmpty()) {
                        setEffects(Effects(audio, videoEffects))
                    }
                }.build()
                val composition = Composition.Builder(EditedMediaItemSequence.Builder(item).build())
                    .setHdrMode(Composition.HDR_MODE_KEEP_HDR)
                    .build()
                t.start(composition, part.path)
            } catch (e: Throwable) {
                failure = e
                done.countDown()
            }
        }
        val holder = ProgressHolder()
        while (!done.await(500, TimeUnit.MILLISECONDS)) {
            if (isCancelled()) {
                handler.post { try { transformer?.cancel() } catch (_: Exception) {} }
                Throttle.retireLater(thread)
                part.delete()
                throw java.util.concurrent.CancellationException("Cancelled")
            }
            val read = CountDownLatch(1)
            handler.post {
                transformer?.let {
                    if (it.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) {
                        onProgress((holder.progress / 100.0).coerceIn(0.0, 0.99))
                    }
                }
                read.countDown()
            }
            read.await(1, TimeUnit.SECONDS)
        }
        Throttle.retireLater(thread)
        failure?.let {
            part.delete()
            throw it
        }
    }

    /** An error and its causes, e.g. "Muxer error ← Unsupported audio format". */
    internal fun describe(e: Throwable): String {
        val parts = mutableListOf<String>()
        var t: Throwable? = e
        while (t != null && parts.size < 4) {
            val text = t.message ?: t.javaClass.simpleName
            if (parts.lastOrNull() != text) parts.add(text)
            t = t.cause
        }
        return parts.joinToString(" ← ")
    }

    /** Leaves the sound as it is (its presence makes the sound re-encoded). */
    private class PassThroughAudio : BaseAudioProcessor() {
        override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
            if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT &&
                inputAudioFormat.encoding != C.ENCODING_PCM_FLOAT
            ) {
                throw AudioProcessor.UnhandledAudioFormatException(inputAudioFormat)
            }
            return inputAudioFormat
        }

        override fun queueInput(inputBuffer: ByteBuffer) {
            val out = replaceOutputBuffer(inputBuffer.remaining())
            out.put(inputBuffer)
            out.flip()
        }
    }
}
