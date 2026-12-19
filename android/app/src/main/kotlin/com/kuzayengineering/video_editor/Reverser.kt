package com.kuzayengineering.video_editor

import android.content.Context
import android.graphics.ImageFormat
import android.hardware.HardwareBuffer
import android.media.Image
import android.media.ImageReader
import android.media.ImageWriter
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import android.media.AudioFormat as PlatformAudioFormat
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.net.Uri
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max
import kotlin.math.min

/**
 * Makes a backwards copy of part of a video.
 *
 * Picture: frames are produced last-to-first. For each one the hardware
 * decoder jumps to the nearest key frame before it and decodes forward to it;
 * that frame goes straight from the decoder to the encoder (no copying, so
 * HDR is kept and memory use stays tiny). Slower than keeping frames in
 * memory, but safe for long 4K clips.
 *
 * Sound: decoded, reversed sample by sample, and re-encoded.
 */
object Reverser {
    /** Free picture slots left for the decoder beside a held batch (with
     * only 4 some phones' decoders stalled). Batch + spare stays well under
     * the phone's limit of 64. */
    private const val SPARE = 20

    @Volatile var progress = 0.0
        private set

    /** The copy being made now (progress belongs to it). */
    @Volatile var current: String? = null
        private set

    /** [progress] for the copy at [output]: 0 while it waits its turn. */
    fun progressOf(output: String?): Double = when {
        output == null || output == current -> progress
        File(output).exists() -> 1.0
        else -> 0.0
    }

    /** How the last reverse went, if it needed the slower way (and why). */
    @Volatile var note: String? = null
        private set

    private const val TIMEOUT_US = 10_000L

    /**
     * Makes the reversed copy of [inUs]–[outUs] of [source]. With
     * [audioOnly] (sound clips, including sound taken from a video), only
     * the sound is reversed, into a sound-only file.
     */
    fun reverse(
        context: Context,
        source: String,
        inUs: Long,
        outUs: Long,
        output: String,
        audioOnly: Boolean = false,
    ) {
        // Already made (e.g. by a request from before the project was
        // opened again, which waited its turn): nothing to do.
        if (File(output).exists()) {
            progress = 1.0
            return
        }
        progress = 0.0
        current = output
        note = null
        val started = System.currentTimeMillis()
        val uri = Uri.parse(source)
        val part = File("$output.part")
        part.delete()
        if (audioOnly) {
            progress = 0.05
            val sound = reverseAudio(context, uri, inUs, outUs)
                ?: throw IllegalStateException("This file has no sound to reverse.")
            progress = 0.9
            writeSoundOnly(sound, part)
            if (!part.renameTo(File(output))) throw IllegalStateException("Could not save the reversed copy.")
            progress = 1.0
            return
        }

        val rotation = MediaMetadataRetriever().let { r ->
            try {
                r.setDataSource(context, uri)
                r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            } finally {
                r.release()
            }
        }

        val audio = try {
            reverseAudio(context, uri, inUs, outUs)
        } catch (e: Exception) {
            null // keep going without sound rather than failing
        }
        progress = 0.1

        // Fast way first (frames kept in batches and handed over in reverse
        // order); if this phone can't do that, the slower frame-by-frame way.
        var expected = 0
        var why = ""
        // Fast way, with smaller batches if the decoder stalls (some need
        // more free picture slots than others).
        var fastOk = false
        for (cap in intArrayOf(24, 12, 6)) {
            fastOk = try {
                part.delete()
                progress = 0.1
                expected = writeReversed(context, uri, inUs, outUs, part, rotation, audio, fast = true, cap = cap)
                val got = countVideoFrames(part)
                if (got != expected) why = "it made $got of $expected frames"
                got == expected
            } catch (e: Throwable) {
                // Including running out of memory: the slower way needs little.
                why = "${e.javaClass.simpleName}: ${e.message} (batches of $cap)"
                false
            }
            // Retried (smaller) when the decoder stalled, or when the
            // encoder couldn't be connected to (e.g. busy a moment ago).
            if (fastOk || !(why.contains("decoder stopped") || why.contains("native window"))) break
            Thread.sleep(1000)
        }
        if (!fastOk) {
            part.delete()
            progress = 0.1
            val slowStart = System.currentTimeMillis()
            writeReversed(context, uri, inUs, outUs, part, rotation, audio, fast = false)
            note = "The fast way failed after ${(slowStart - started) / 1000} s ($why); " +
                "the slower way took ${(System.currentTimeMillis() - slowStart) / 1000} s."
        }
        if (!part.renameTo(File(output))) throw IllegalStateException("Could not save the reversed copy.")
        progress = 1.0
    }

    private fun writeReversed(
        context: Context,
        uri: Uri,
        inUs: Long,
        outUs: Long,
        part: File,
        rotation: Int,
        audio: EncodedAudio?,
        fast: Boolean,
        cap: Int = 24,
    ): Int {
        val muxer = MediaMuxer(part.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        muxer.setOrientationHint(rotation)
        try {
            return reverseVideo(context, uri, inUs, outUs, muxer, audio, fast, cap)
        } finally {
            try {
                muxer.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun countVideoFrames(file: File): Int {
        val ex = MediaExtractor()
        try {
            ex.setDataSource(file.absolutePath)
            for (i in 0 until ex.trackCount) {
                if (ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true) {
                    ex.selectTrack(i)
                    var n = 0
                    while (ex.sampleTime >= 0) {
                        n++
                        ex.advance()
                    }
                    return n
                }
            }
            return 0
        } finally {
            ex.release()
        }
    }

    // -------------------------------------------------------------------------
    // Sound
    // -------------------------------------------------------------------------

    /** A sound-only MP4 (M4A) file holding [audio]. */
    private fun writeSoundOnly(audio: EncodedAudio, file: File) {
        val muxer = MediaMuxer(file.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        try {
            val track = muxer.addTrack(audio.format)
            muxer.start()
            for ((bytes, info) in audio.samples) {
                muxer.writeSampleData(track, ByteBuffer.wrap(bytes), info)
            }
            muxer.stop()
        } finally {
            muxer.release()
        }
    }

    private class EncodedAudio(
        val format: MediaFormat,
        val samples: List<Pair<ByteArray, MediaCodec.BufferInfo>>,
    )

    private fun reverseAudio(context: Context, uri: Uri, inUs: Long, outUs: Long): EncodedAudio? {
        val ex = MediaExtractor()
        ex.setDataSource(context, uri, null)
        var track = -1
        for (i in 0 until ex.trackCount) {
            if (ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                track = i
                break
            }
        }
        if (track < 0) {
            ex.release()
            return null
        }
        val inFormat = ex.getTrackFormat(track)
        ex.selectTrack(track)
        ex.seekTo(inUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
        val decoder = MediaCodec.createDecoderByType(inFormat.getString(MediaFormat.KEY_MIME)!!)
        decoder.configure(inFormat, null, null, 0)
        decoder.start()
        var rate = inFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels = inFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        var isFloat = false
        var pcm = ShortArray(1 shl 20)
        var count = 0 // shorts stored
        val info = MediaCodec.BufferInfo()
        var inputDone = false
        try {
            loop@ while (true) {
                if (!inputDone) {
                    val i = decoder.dequeueInputBuffer(TIMEOUT_US)
                    if (i >= 0) {
                        val size = ex.readSampleData(decoder.getInputBuffer(i)!!, 0)
                        if (size < 0 || ex.sampleTime > outUs + 100_000) {
                            decoder.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            decoder.queueInputBuffer(i, 0, size, ex.sampleTime, 0)
                            ex.advance()
                        }
                    }
                }
                val o = decoder.dequeueOutputBuffer(info, TIMEOUT_US)
                when {
                    o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val f = decoder.outputFormat
                        rate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        isFloat = f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                            f.getInteger(MediaFormat.KEY_PCM_ENCODING) == PlatformAudioFormat.ENCODING_PCM_FLOAT
                    }
                    o >= 0 -> {
                        val buf = decoder.getOutputBuffer(o)!!.order(ByteOrder.nativeOrder())
                        buf.position(info.offset)
                        buf.limit(info.offset + info.size)
                        val bytesPer = if (isFloat) 4 else 2
                        var t = info.presentationTimeUs
                        val frameUs = 1_000_000.0 / rate
                        var frameIndex = 0L
                        while (buf.remaining() >= bytesPer * channels) {
                            val ts = t + (frameIndex * frameUs).toLong()
                            val keep = ts >= inUs && ts < outUs
                            for (c in 0 until channels) {
                                val v: Short = if (isFloat) {
                                    (buf.float.coerceIn(-1f, 1f) * 32767).toInt().toShort()
                                } else buf.short
                                if (keep) {
                                    if (count == pcm.size) pcm = pcm.copyOf(pcm.size * 2)
                                    pcm[count++] = v
                                }
                            }
                            frameIndex++
                        }
                        decoder.releaseOutputBuffer(o, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break@loop
                    }
                }
            }
        } finally {
            decoder.stop()
            decoder.release()
            ex.release()
        }
        if (count == 0) return null

        // Reverse whole frames (all channels of one moment stay together).
        val frames = count / channels
        val reversed = ShortArray(frames * channels)
        for (f in 0 until frames) {
            val src = (frames - 1 - f) * channels
            for (c in 0 until channels) reversed[f * channels + c] = pcm[src + c]
        }
        return encodeAac(reversed, rate, channels)
    }

    private fun encodeAac(pcm: ShortArray, rate: Int, channels: Int): EncodedAudio {
        val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, rate, channels).apply {
            setInteger(MediaFormat.KEY_BIT_RATE, 256_000)
            setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 64 * 1024)
        }
        val enc = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        enc.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        enc.start()
        val out = mutableListOf<Pair<ByteArray, MediaCodec.BufferInfo>>()
        var outFormat: MediaFormat? = null
        val info = MediaCodec.BufferInfo()
        var pos = 0
        var inputDone = false
        try {
            while (true) {
                if (!inputDone) {
                    val i = enc.dequeueInputBuffer(TIMEOUT_US)
                    if (i >= 0) {
                        val buf = enc.getInputBuffer(i)!!.order(ByteOrder.nativeOrder())
                        buf.clear()
                        val n = min(buf.capacity() / 2, pcm.size - pos)
                        if (n <= 0) {
                            enc.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            val frames = n / channels
                            val shorts = frames * channels
                            buf.asShortBuffer().put(pcm, pos, shorts)
                            val ptsUs = (pos / channels) * 1_000_000L / rate
                            enc.queueInputBuffer(i, 0, shorts * 2, ptsUs, 0)
                            pos += shorts
                            if (shorts == 0) {
                                pos = pcm.size
                            }
                        }
                    }
                }
                val o = enc.dequeueOutputBuffer(info, TIMEOUT_US)
                if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    outFormat = enc.outputFormat
                } else if (o >= 0) {
                    if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 && info.size > 0) {
                        val buf = enc.getOutputBuffer(o)!!
                        buf.position(info.offset)
                        buf.limit(info.offset + info.size)
                        val bytes = ByteArray(info.size)
                        buf.get(bytes)
                        val copy = MediaCodec.BufferInfo()
                        copy.set(0, info.size, info.presentationTimeUs, info.flags)
                        out += bytes to copy
                    }
                    enc.releaseOutputBuffer(o, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                }
            }
        } finally {
            enc.stop()
            enc.release()
        }
        return EncodedAudio(outFormat ?: throw IllegalStateException("AAC encoder gave no format"), out)
    }

    // -------------------------------------------------------------------------
    // Picture
    // -------------------------------------------------------------------------

    private fun reverseVideo(
        context: Context,
        uri: Uri,
        inUs: Long,
        outUs: Long,
        muxer: MediaMuxer,
        audio: EncodedAudio?,
        fast: Boolean,
        cap: Int = 24,
    ): Int {
        val ex = MediaExtractor()
        ex.setDataSource(context, uri, null)
        var track = -1
        for (i in 0 until ex.trackCount) {
            if (ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true) {
                track = i
                break
            }
        }
        if (track < 0) throw IllegalStateException("The file has no video picture.")
        val src = ex.getTrackFormat(track)
        ex.selectTrack(track)

        // Every frame time in the range, and every key frame (decoding has
        // to start from one).
        val frameTimes = ArrayList<Long>()
        val keyFrames = ArrayList<Long>()
        // From the full frame at or before the clip's start (not the start
        // of the file: a few seconds late in a long video took seconds).
        ex.seekTo(inUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
        if (ex.sampleTime < 0 || ex.sampleTime > inUs) ex.seekTo(0, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
        val span = maxOf(1L, outUs - inUs)
        while (true) {
            val t = ex.sampleTime
            if (t < 0) break
            if (ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) keyFrames += t
            if (t in inUs until outUs) frameTimes += t
            if (t > outUs + 2_000_000) break
            progress = 0.1 + 0.02 * ((t - inUs).toDouble() / span).coerceIn(0.0, 1.0)
            ex.advance()
        }
        frameTimes.sort()
        keyFrames.sort()
        if (frameTimes.isEmpty()) throw IllegalStateException("No video frames in that part of the file.")

        val srcMime = src.getString(MediaFormat.KEY_MIME)!!
        val width = src.getInteger(MediaFormat.KEY_WIDTH)
        val height = src.getInteger(MediaFormat.KEY_HEIGHT)
        val fps = if (frameTimes.size > 1) {
            (frameTimes.size - 1) * 1_000_000.0 / (frameTimes.last() - frameTimes.first())
        } else 30.0
        val transfer = if (src.containsKey(MediaFormat.KEY_COLOR_TRANSFER)) src.getInteger(MediaFormat.KEY_COLOR_TRANSFER) else -1
        val hdr = transfer == MediaFormat.COLOR_TRANSFER_HLG || transfer == MediaFormat.COLOR_TRANSFER_ST2084
        val outMime = if (hdr || srcMime == MediaFormat.MIMETYPE_VIDEO_HEVC) {
            MediaFormat.MIMETYPE_VIDEO_HEVC
        } else MediaFormat.MIMETYPE_VIDEO_AVC

        val encFormat = MediaFormat.createVideoFormat(outMime, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            // High quality: this copy is edited and re-encoded again later.
            setInteger(MediaFormat.KEY_BIT_RATE, min(200_000_000.0, width * height * fps * 0.25).toInt())
            setInteger(MediaFormat.KEY_FRAME_RATE, max(1, Math.round(fps).toInt()))
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            for (key in listOf(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.KEY_COLOR_RANGE)) {
                if (src.containsKey(key)) setInteger(key, src.getInteger(key))
            }
            if (src.containsKey(MediaFormat.KEY_HDR_STATIC_INFO)) {
                setByteBuffer(MediaFormat.KEY_HDR_STATIC_INFO, src.getByteBuffer(MediaFormat.KEY_HDR_STATIC_INFO))
            }
            if (hdr) setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10)
        }
        val encoder = MediaCodec.createEncoderByType(outMime)
        encoder.configure(encFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val surface = encoder.createInputSurface()
        encoder.start()

        // Fast way: the decoder draws into an image queue we control, so a
        // batch of frames can be held and passed to the encoder backwards.
        val bytesPerFrame = width.toLong() * height * (if (hdr) 3 else 2)
        // Up to about 250 MB of frames at a time (more ran phones out of
        // memory and closed the app), and at most 30: the phone's frame
        // queue holds 64 in all, shared with the decoder's own working
        // frames, and asking for too many there stops the app outright.
        // Bigger batches mean less decoding again (4K HDR at 250 MB was only
        // 10 frames, so each second was decoded several times): a fifth of
        // the memory free now, between 250 and 700 MB.
        val free = try {
            val info = android.app.ActivityManager.MemoryInfo()
            (context.getSystemService(Context.ACTIVITY_SERVICE) as android.app.ActivityManager)
                .getMemoryInfo(info)
            info.availMem
        } catch (_: Exception) {
            0L
        }
        val budget = (free / 5).coerceIn(250L * 1024 * 1024, 700L * 1024 * 1024)
        val batch = if (fast) (budget / bytesPerFrame).toInt().coerceIn(4, cap) else 0
        var reader: ImageReader? = null
        var writer: ImageWriter? = null
        var readerThread: HandlerThread? = null
        val images = LinkedBlockingQueue<Image>()
        if (fast) {
            readerThread = HandlerThread("reverse-frames").apply { start() }
            reader = ImageReader.newInstance(
                width, height, ImageFormat.PRIVATE, batch + SPARE,
                HardwareBuffer.USAGE_VIDEO_ENCODE or HardwareBuffer.USAGE_GPU_SAMPLED_IMAGE,
            ).apply {
                setOnImageAvailableListener({ r -> r.acquireNextImage()?.let { images.put(it) } }, Handler(readerThread.looper))
            }
            // The plain way: the pictures are handed over as they come from
            // the decoder (opaque, with their own colour information). A
            // writer built with its own colour space counts as a different
            // kind on some phones, which then refuse the pictures.
            writer = ImageWriter.newInstance(surface, batch + SPARE, ImageFormat.PRIVATE)
        }

        val decoder = MediaCodec.createDecoderByType(srcMime)
        decoder.configure(src, if (fast) reader!!.surface else surface, null, 0)
        decoder.start()

        var muxerStarted = false
        var videoTrack = -1
        val encInfo = MediaCodec.BufferInfo()

        // The encoder's output is collected all the time on its own thread:
        // an encoder whose output isn't collected stops taking frames, and
        // then keeps holding the frame memory the next batch needs (it got
        // stuck at 10 %).
        val stopDrain = java.util.concurrent.atomic.AtomicBoolean(false)
        val drainError = java.util.concurrent.atomic.AtomicReference<Throwable?>(null)
        fun drainEncoder() {
            while (true) {
                val o = encoder.dequeueOutputBuffer(encInfo, TIMEOUT_US)
                when {
                    o == MediaCodec.INFO_TRY_AGAIN_LATER -> if (stopDrain.get()) return
                    o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        videoTrack = muxer.addTrack(encoder.outputFormat)
                        val audioTrack = audio?.let { muxer.addTrack(it.format) }
                        muxer.start()
                        muxerStarted = true
                        if (audio != null && audioTrack != null) {
                            for ((bytes, info) in audio.samples) {
                                muxer.writeSampleData(audioTrack, ByteBuffer.wrap(bytes), info)
                            }
                        }
                    }
                    o >= 0 -> {
                        val buf = encoder.getOutputBuffer(o)!!
                        if (encInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 &&
                            encInfo.size > 0 && muxerStarted
                        ) {
                            buf.position(encInfo.offset)
                            buf.limit(encInfo.offset + encInfo.size)
                            muxer.writeSampleData(videoTrack, buf, encInfo)
                        }
                        encoder.releaseOutputBuffer(o, false)
                        if (encInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                    }
                }
            }
        }

        val drainThread = Thread({
            try {
                drainEncoder()
            } catch (e: Throwable) {
                drainError.set(e)
            }
        }, "reverse-encode").apply { start() }
        fun checkDrain() {
            drainError.get()?.let { throw IllegalStateException("The encoder failed: ${it.message}", it) }
        }

        val decInfo = MediaCodec.BufferInfo()
        val n = frameTimes.size
        // Nothing coming out of the decoder for this long: give up (the
        // slower way is tried next) rather than wait forever.
        val stallMs = if (fast) 5_000L else 15_000L
        /** When frame [i] (source order) appears in the reversed copy. */
        fun outPtsOf(i: Int): Long = max(0L, outUs - (if (i + 1 < n) frameTimes[i + 1] else outUs))
        try {
            if (fast) {
                var end = n // frames [start, end) form the next batch, last batch first
                var done = 0
                while (end > 0) {
                    // Batches follow the key frames: each batch is (the end
                    // of) one stretch from a key frame, so every frame is
                    // decoded once, instead of decoding up to a second of
                    // frames before each batch just to throw them away.
                    val gopKey = keyFrames.lastOrNull { it <= frameTimes[end - 1] } ?: keyFrames.first()
                    var gopStart = frameTimes.binarySearch(gopKey).let { if (it >= 0) it else -(it + 1) }
                    gopStart = gopStart.coerceIn(0, end - 1)
                    val start = max(gopStart, end - batch)
                    val first = frameTimes[start]
                    val last = frameTimes[end - 1]
                    val key = keyFrames.lastOrNull { it <= first } ?: keyFrames.first()
                    ex.seekTo(key, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
                    decoder.flush()
                    val held = HashMap<Int, Image>()
                    var inputDone = false
                    var outputDone = false
                    var lastOutput = System.currentTimeMillis()
                    while (held.size < end - start && !outputDone) {
                        checkDrain()
                        if (System.currentTimeMillis() - lastOutput > stallMs) {
                            held.values.forEach { it.close() }
                            throw IllegalStateException("the decoder stopped")
                        }
                        if (!inputDone) {
                            val i = decoder.dequeueInputBuffer(TIMEOUT_US)
                            if (i >= 0) {
                                val size = ex.readSampleData(decoder.getInputBuffer(i)!!, 0)
                                if (size < 0) {
                                    decoder.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                    inputDone = true
                                } else {
                                    decoder.queueInputBuffer(i, 0, size, ex.sampleTime, 0)
                                    ex.advance()
                                }
                            }
                        }
                        val o = decoder.dequeueOutputBuffer(decInfo, TIMEOUT_US)
                        if (o >= 0) {
                            lastOutput = System.currentTimeMillis()
                            val t = decInfo.presentationTimeUs
                            if (decInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                            if (t in first..last && decInfo.size >= 0 && !outputDone) {
                                decoder.releaseOutputBuffer(o, t * 1000)
                                val img = images.poll(2, TimeUnit.SECONDS)
                                    ?: throw IllegalStateException("frame did not arrive")
                                val idx = frameTimes.binarySearch(img.timestamp / 1000).let {
                                    if (it >= 0) it else -(it + 1)
                                }.coerceIn(start, end - 1)
                                held.put(idx, img)?.close()
                            } else {
                                decoder.releaseOutputBuffer(o, false)
                                if (t > last) outputDone = true
                            }
                        }
                    }
                    if (held.size < end - start) {
                        held.values.forEach { it.close() }
                        throw IllegalStateException("missing frames")
                    }
                    // Hand the batch to the encoder newest-first.
                    for (idx in end - 1 downTo start) {
                        val img = held.getValue(idx)
                        img.timestamp = outPtsOf(idx) * 1000
                        writer!!.queueInputImage(img)
                        done++
                        progress = 0.12 + 0.86 * done / n
                    }
                    end = start
                }
            } else for (k in 0 until n) {
                val target = frameTimes[n - 1 - k]
                // How long this frame was shown, so the reversed timing matches.
                val outPts = outPtsOf(n - 1 - k)

                val key = keyFrames.lastOrNull { it <= target } ?: keyFrames.first()
                ex.seekTo(key, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
                decoder.flush()
                var inputDone = false
                var rendered = false
                var lastOutput = System.currentTimeMillis()
                while (!rendered) {
                    checkDrain()
                    if (System.currentTimeMillis() - lastOutput > stallMs) {
                        throw IllegalStateException("The decoder stopped responding.")
                    }
                    if (!inputDone) {
                        val i = decoder.dequeueInputBuffer(TIMEOUT_US)
                        if (i >= 0) {
                            val size = ex.readSampleData(decoder.getInputBuffer(i)!!, 0)
                            if (size < 0) {
                                decoder.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputDone = true
                            } else {
                                decoder.queueInputBuffer(i, 0, size, ex.sampleTime, 0)
                                ex.advance()
                            }
                        }
                    }
                    val o = decoder.dequeueOutputBuffer(decInfo, TIMEOUT_US)
                    if (o >= 0) {
                        lastOutput = System.currentTimeMillis()
                        val eos = decInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        if (decInfo.presentationTimeUs >= target || (eos && decInfo.size > 0)) {
                            decoder.releaseOutputBuffer(o, outPts * 1000)
                            rendered = true
                        } else {
                            decoder.releaseOutputBuffer(o, false)
                            if (eos) rendered = true // nothing more to show
                        }
                    }
                }
                progress = 0.12 + 0.86 * (k + 1) / n
            }
            encoder.signalEndOfInputStream()
            // The rest comes out, up to the end-of-stream mark.
            drainThread.join(30_000)
            if (drainThread.isAlive) throw IllegalStateException("The encoder did not finish.")
            checkDrain()
        } finally {
            stopDrain.set(true)
            drainThread.join(5_000)
            decoder.stop()
            decoder.release()
            writer?.close()
            reader?.close()
            readerThread?.quitSafely()
            images.forEach { it.close() }
            encoder.stop()
            encoder.release()
            surface.release()
            ex.release()
        }
        if (!muxerStarted) throw IllegalStateException("The encoder produced no video.")
        muxer.stop()
        return n
    }
}
