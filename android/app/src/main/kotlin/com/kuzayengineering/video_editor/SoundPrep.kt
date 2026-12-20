package com.kuzayengineering.video_editor

import android.content.Context
import android.media.AudioFormat as PlatformAudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessingPipeline
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.SonicAudioProcessor
import com.google.common.collect.ImmutableList
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Makes the sound effects of sound-track clips before an export.
 *
 * A clip with sound effects (noise reduction, pitch, equalizer, echo) is
 * read, run through its effects here, turned into 48 kHz stereo and saved
 * as a plain sound file. The export then uses that file with no effects
 * left to apply. Done inside the export, one such clip (44.1 kHz, from a
 * video) kept producing sound for ever and the export never finished.
 */
object SoundPrep {
    private const val RATE = 48_000
    private const val CHANNELS = 2

    /** Whether any of [tracks] has a clip with sound effects. */
    fun needed(tracks: List<List<Segment>>): Boolean = tracks.any { t -> t.any { it.fx != null } }

    /**
     * [tracks] with each sound-effects clip replaced by a made file. A clip
     * that can't be made keeps its effects (as before). [cancelled] stops
     * early (the rest are left as they are).
     */
    fun prepare(context: Context, tracks: List<List<Segment>>, cancelled: () -> Boolean): List<List<Segment>> {
        val dir = File(context.cacheDir, "sound-prep")
        dir.deleteRecursively()
        dir.mkdirs()
        var n = 0
        return tracks.map { track ->
            track.map { s ->
                if (s.fx == null || cancelled()) return@map s
                val out = File(dir, "fx-${++n}.wav")
                try {
                    render(context, s, out)
                    s.copy(
                        source = Uri.fromFile(out).toString(),
                        inUs = 0,
                        outUs = s.lengthUs,
                        sourceDurationUs = s.lengthUs,
                        fx = null,
                    )
                } catch (e: Exception) {
                    android.util.Log.w("SoundPrep", "Couldn't make ${s.source}", e)
                    out.delete()
                    s
                }
            }
        }
    }

    /** Reads [s]'s part of its file, applies its sound effects, writes a WAV. */
    private fun render(context: Context, s: Segment, out: File) {
        val extractor = MediaExtractor()
        val uri = Uri.parse(s.source)
        if (uri.scheme == null) extractor.setDataSource(s.source) else extractor.setDataSource(context, uri, null)
        var codec: MediaCodec? = null
        val wav = Wav(out)
        try {
            var track = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                    track = i
                    format = f
                    break
                }
            }
            val wantFrames = s.lengthUs * RATE / 1_000_000L
            if (track < 0 || format == null) {
                // No sound in the file: silence of the right length.
                wav.silence(wantFrames)
                return
            }
            extractor.selectTrack(track)
            extractor.seekTo(s.inUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val c = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            codec = c
            c.configure(format, null, null, 0)
            c.start()

            var sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var isFloat = false
            var pipeline: AudioProcessingPipeline? = null
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var ended = false
            var idle = 0
            while (!ended) {
                if (!inputDone) {
                    val inIndex = c.dequeueInputBuffer(10_000)
                    if (inIndex >= 0) {
                        val buf = c.getInputBuffer(inIndex)!!
                        val size = extractor.readSampleData(buf, 0)
                        if (size < 0 || extractor.sampleTime > s.outUs + 100_000L) {
                            c.queueInputBuffer(inIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            c.queueInputBuffer(inIndex, 0, size, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val outIndex = c.dequeueOutputBuffer(info, 10_000)
                if (outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val f = c.outputFormat
                    sampleRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    isFloat = f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                        f.getInteger(MediaFormat.KEY_PCM_ENCODING) == PlatformAudioFormat.ENCODING_PCM_FLOAT
                } else if (outIndex >= 0) {
                    idle = 0
                    val buf = c.getOutputBuffer(outIndex)!!.order(ByteOrder.nativeOrder())
                    buf.position(info.offset)
                    buf.limit(info.offset + info.size)
                    val bytesPerFrame = channels * (if (isFloat) 4 else 2)
                    // Only the clip's part: skip what's before its start and
                    // stop at its end.
                    val startUs = info.presentationTimeUs
                    val frames = buf.remaining() / bytesPerFrame
                    val skip = ((s.inUs - startUs) * sampleRate / 1_000_000L).coerceIn(0L, frames.toLong()).toInt()
                    val keep = ((s.outUs - startUs) * sampleRate / 1_000_000L).coerceIn(0L, frames.toLong()).toInt()
                    if (keep > skip) {
                        val p = pipeline ?: makePipeline(s, sampleRate, channels, isFloat).also {
                            pipeline = it
                            wav.setFormat(
                                if (it.isOperational) it.outputAudioFormat
                                else AudioProcessor.AudioFormat(
                                    sampleRate, channels,
                                    if (isFloat) C.ENCODING_PCM_FLOAT else C.ENCODING_PCM_16BIT,
                                )
                            )
                        }
                        val part = ByteBuffer.allocateDirect((keep - skip) * bytesPerFrame).order(ByteOrder.nativeOrder())
                        buf.position(info.offset + skip * bytesPerFrame)
                        buf.limit(info.offset + keep * bytesPerFrame)
                        part.put(buf).flip()
                        if (!p.isOperational) {
                            wav.write(part, wantFrames)
                        } else {
                            var tries = 0
                            while (part.hasRemaining() && tries++ < 1000) {
                                p.queueInput(part)
                                wav.write(p.output, wantFrames)
                            }
                        }
                    }
                    c.releaseOutputBuffer(outIndex, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0 || startUs >= s.outUs) ended = true
                } else if (inputDone && ++idle > 300) {
                    ended = true // the decoder stopped answering (3 s)
                }
            }
            pipeline?.takeIf { it.isOperational }?.let { p ->
                p.queueEndOfStream()
                // Bounded: the effects only let out what came in (plus a short tail).
                var guard = 0
                while (!p.isEnded && guard++ < 10_000 && wav.frames < wantFrames) wav.write(p.output, wantFrames)
            }
            wav.silence(wantFrames - wav.frames)
        } finally {
            try { codec?.stop() } catch (_: Exception) {}
            try { codec?.release() } catch (_: Exception) {}
            extractor.release()
            wav.close()
        }
    }

    private fun makePipeline(s: Segment, rate: Int, channels: Int, isFloat: Boolean): AudioProcessingPipeline {
        val list = CompositionFactory.soundEffects(s).toMutableList<AudioProcessor>()
        if (rate != RATE) list += SonicAudioProcessor().apply { setOutputSampleRateHz(RATE) }
        val p = AudioProcessingPipeline(ImmutableList.copyOf(list))
        p.configure(
            AudioProcessor.AudioFormat(rate, channels, if (isFloat) C.ENCODING_PCM_FLOAT else C.ENCODING_PCM_16BIT)
        )
        p.flush(AudioProcessor.StreamMetadata.DEFAULT)
        return p
    }

    /** A 48 kHz stereo 16-bit WAV file, written as the sound comes. */
    private class Wav(file: File) {
        private val raf = RandomAccessFile(file, "rw").apply { setLength(0); write(ByteArray(44)) }
        var frames = 0L
            private set
        private var format: AudioProcessor.AudioFormat? = null

        /** Takes the pipeline's output (in its output format), up to [maxFrames] in all. */
        fun write(data: ByteBuffer, maxFrames: Long) {
            if (!data.hasRemaining()) return
            data.order(ByteOrder.nativeOrder())
            val f = format
            val ch = f?.channelCount ?: CHANNELS
            val isFloat = f?.encoding == C.ENCODING_PCM_FLOAT
            val bpf = ch * (if (isFloat) 4 else 2)
            val n = data.remaining() / bpf
            val room = (maxFrames - frames).coerceAtLeast(0L).toInt()
            val take = minOf(n, room)
            val out = ByteArray(take * CHANNELS * 2)
            val o = ByteBuffer.wrap(out).order(ByteOrder.LITTLE_ENDIAN)
            for (i in 0 until take) {
                var l = 0f
                var r = 0f
                for (c in 0 until ch) {
                    val v = if (isFloat) data.float else data.short / 32768f
                    if (c == 0) l = v
                    if (c == 1) r = v
                }
                if (ch == 1) r = l
                o.putShort((l.coerceIn(-1f, 1f) * 32767).toInt().toShort())
                o.putShort((r.coerceIn(-1f, 1f) * 32767).toInt().toShort())
            }
            data.position(data.limit())
            raf.write(out)
            frames += take
        }

        fun setFormat(f: AudioProcessor.AudioFormat) {
            format = f
        }

        fun silence(n: Long) {
            if (n <= 0) return
            val chunk = ByteArray(4096 * CHANNELS * 2)
            var left = n
            while (left > 0) {
                val k = minOf(left, 4096L).toInt()
                raf.write(chunk, 0, k * CHANNELS * 2)
                left -= k
            }
            frames += n
        }

        fun close() {
            val dataBytes = frames * CHANNELS * 2
            val h = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
            h.put("RIFF".toByteArray()).putInt((36 + dataBytes).toInt()).put("WAVE".toByteArray())
            h.put("fmt ".toByteArray()).putInt(16).putShort(1).putShort(CHANNELS.toShort())
            h.putInt(RATE).putInt(RATE * CHANNELS * 2).putShort((CHANNELS * 2).toShort()).putShort(16)
            h.put("data".toByteArray()).putInt(dataBytes.toInt())
            raf.seek(0)
            raf.write(h.array())
            raf.close()
        }
    }
}
