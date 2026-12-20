package com.kuzayengineering.video_editor

import androidx.media3.common.Format
import androidx.media3.common.Metadata
import androidx.media3.common.MimeTypes
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.muxer.BufferInfo
import androidx.media3.muxer.Muxer
import androidx.media3.transformer.DefaultMuxer
import com.google.common.collect.ImmutableList
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap

/**
 * What an export has got through so far, for the report when one gets
 * stuck: how far the finished picture and sound were written, and which
 * clip each sound track was on.
 */
object ExportTrace {
    /** Per sound track (or the main clips' sound): where it is. */
    val where = ConcurrentHashMap<String, String>()
    @Volatile var videoUs = -1L
    @Volatile var videoFrames = 0
    @Volatile var audioUs = -1L
    /** The video's length: sound after it isn't written. */
    @Volatile var endUs = Long.MAX_VALUE
    /** Sound after the end that was left out. */
    @Volatile var audioDroppedUs = -1L

    fun reset(lengthUs: Long = Long.MAX_VALUE) {
        endUs = if (lengthUs > 0) lengthUs else Long.MAX_VALUE
        audioDroppedUs = -1L
        caps.clear()
        where.clear()
        cut.clear()
        videoUs = -1L
        videoFrames = 0
        audioUs = -1L
    }

    fun report(): String = buildString {
        fun s(us: Long) = if (us < 0) "nothing" else "%.2f s".format(us / 1e6)
        append("written: picture to ${s(videoUs)} ($videoFrames frames), sound to ${s(audioUs)}")
        for ((k, v) in where.toSortedMap()) append("\n$k: $v")
        for ((k, v) in cut.toSortedMap()) append("\n$k: $v")
        for ((k, v) in caps.toSortedMap()) append("\n$k (length check): $v")
        if (audioDroppedUs >= 0) append("\nsound after the end left out, up to ${s(audioDroppedUs)}")
    }

    /** Whether the whole picture and the sound to its end are written. */
    fun everythingWritten(): Boolean {
        val end = endUs
        if (end == Long.MAX_VALUE) return false
        val margin = 50_000L
        return videoUs >= end - margin && (audioDroppedUs >= 0 || audioUs >= end - margin)
    }

    /** Wraps the normal file writer to note how far each track got. */
    class MuxerFactory : Muxer.Factory {
        private val inner = DefaultMuxer.Factory()

        override fun create(path: String): Muxer {
            val m = inner.create(path)
            return object : Muxer {
                private val video = HashSet<Int>()

                override fun addTrack(format: Format): Int {
                    val id = m.addTrack(format)
                    if (MimeTypes.isVideo(format.sampleMimeType)) video.add(id)
                    return id
                }

                override fun writeSampleData(trackId: Int, byteBuffer: ByteBuffer, bufferInfo: BufferInfo) {
                    if (trackId !in video && bufferInfo.presentationTimeUs > endUs + 20_000L) {
                        // Sound after the end of the video: left out.
                        audioDroppedUs = maxOf(audioDroppedUs, bufferInfo.presentationTimeUs)
                        return
                    }
                    m.writeSampleData(trackId, byteBuffer, bufferInfo)
                    if (trackId in video) {
                        videoUs = maxOf(videoUs, bufferInfo.presentationTimeUs)
                        videoFrames++
                    } else {
                        audioUs = maxOf(audioUs, bufferInfo.presentationTimeUs)
                    }
                }

                override fun addMetadataEntry(metadataEntry: Metadata.Entry) = m.addMetadataEntry(metadataEntry)

                override fun close() = m.close()
            }
        }

        override fun getSupportedSampleMimeTypes(trackType: Int): ImmutableList<String> =
            inner.getSupportedSampleMimeTypes(trackType)

        override fun supportsWritingNegativeTimestampsInEditList(): Boolean =
            inner.supportsWritingNegativeTimestampsInEditList()
    }

    /** Passes sound through unchanged, noting how much of clip [item] of
     * [track] has gone by and whether it finished. */
    class Tracer(private val track: String, private val item: Int) : BaseAudioProcessor() {
        private var frames = 0L

        override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat =
            inputAudioFormat

        override fun queueInput(inputBuffer: ByteBuffer) {
            val n = inputBuffer.remaining()
            if (n == 0) return
            replaceOutputBuffer(n).put(inputBuffer).flip()
            val f = inputAudioFormat
            if (f.bytesPerFrame > 0) frames += n / f.bytesPerFrame
            val secs = if (f.sampleRate > 0) frames.toDouble() / f.sampleRate else 0.0
            where[track] = "clip ${item + 1}, %.2f s into it (%d Hz, %d ch, enc %d)".format(
                secs, f.sampleRate, f.channelCount, f.encoding,
            )
        }

        override fun onQueueEndOfStream() {
            val f = inputAudioFormat
            val secs = if (f.sampleRate > 0) frames.toDouble() / f.sampleRate else 0.0
            where[track] = "clip ${item + 1} finished (%.2f s)".format(secs)
        }

        override fun onFlush() {
            frames = 0
        }
    }

    /**
     * Lets through at most [maxUs] of a sound clip and drops the rest.
     * On one phone a sound clip taken from a video kept playing far past
     * its end (163 s of a 4.6 s clip), so the sound ran on long after the
     * picture and the export never finished. [maxUs] has room to spare,
     * so it only ever cuts sound that shouldn't be there.
     */
    class LengthCap(
        private val maxUs: Long,
        private val track: String?,
        private val item: Int,
    ) : BaseAudioProcessor() {
        private var frames = 0L
        private var dropped = 0L

        override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat =
            inputAudioFormat

        override fun queueInput(inputBuffer: ByteBuffer) {
            val n = inputBuffer.remaining()
            if (n == 0) return
            val f = inputAudioFormat
            if (f.bytesPerFrame <= 0 || f.sampleRate <= 0) {
                replaceOutputBuffer(n).put(inputBuffer).flip()
                return
            }
            val limit = maxUs * f.sampleRate / 1_000_000L
            val inFrames = (n / f.bytesPerFrame).toLong()
            val keep = (limit - frames).coerceIn(0L, inFrames)
            frames += inFrames
            if (keep < inFrames) {
                dropped += inFrames - keep
                if (track != null) {
                    cut[track] = "clip ${item + 1} ran on: %.2f s cut".format(dropped.toDouble() / f.sampleRate)
                }
            }
            if (track != null) {
                caps[track] = "clip ${item + 1}: %.2f s in, limit %.2f s (%d Hz, %d ch, enc %d)".format(
                    frames.toDouble() / f.sampleRate, maxUs / 1e6, f.sampleRate, f.channelCount, f.encoding,
                )
            }
            val bytes = (keep * f.bytesPerFrame).toInt()
            val out = replaceOutputBuffer(bytes)
            if (bytes > 0) {
                val end = inputBuffer.limit()
                inputBuffer.limit(inputBuffer.position() + bytes)
                out.put(inputBuffer)
                inputBuffer.limit(end)
            }
            inputBuffer.position(inputBuffer.limit())
            out.flip()
        }

        override fun onFlush() {
            frames = 0
            dropped = 0
        }
    }

    /** Per sound track: sound that ran on past its clip's end and was cut. */
    val cut = ConcurrentHashMap<String, String>()

    /** Per sound track: what the latest length check saw. */
    val caps = ConcurrentHashMap<String, String>()
}
