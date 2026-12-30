package com.kuzayengineering.video_editor

import android.content.Context
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * A clip's sound effects, as sent by the Flutter side (AudioFx.toEngineMap):
 * pitch factor, equalizer bands [Hz, Q, dB] and echo taps [ms, gain] for
 * the delay and the reverb.
 */
data class FxSpec(
    val pitch: Double = 1.0,
    val eq: List<DoubleArray> = emptyList(),
    val delayTaps: List<DoubleArray> = emptyList(),
    val reverbTaps: List<DoubleArray> = emptyList(),
    val noise: NoiseSpec? = null,
    val level: LevelSpec? = null,
) {
    val hasFilters: Boolean get() =
        eq.isNotEmpty() || delayTaps.isNotEmpty() || reverbTaps.isNotEmpty() || level != null

    companion object {
        val NONE = FxSpec()

        fun from(m: Map<*, *>?): FxSpec? {
            if (m == null) return null
            fun rows(key: String) = (m[key] as List<*>?)?.map { row ->
                (row as List<*>).map { (it as Number).toDouble() }.toDoubleArray()
            } ?: emptyList()
            return FxSpec(
                (m["pitch"] as Number?)?.toDouble() ?: 1.0,
                rows("eq"),
                rows("delayTaps"),
                rows("reverbTaps"),
                NoiseSpec.from(m["noise"] as Map<*, *>?),
                LevelSpec.from(m["level"] as Map<*, *>?),
            )
        }
    }
}

/**
 * The leveler's settings (AudioFx's level): sound above [thresholdDb] is
 * turned down by [ratio], everything lifted by [makeupDb], and peaks held
 * at [limitDb]. With [compress] off, only the limiter (a finished mix).
 */
data class LevelSpec(
    val thresholdDb: Double,
    val ratio: Double,
    val makeupDb: Double,
    val attackMs: Double,
    val releaseMs: Double,
    val limitDb: Double,
    val compress: Boolean = true,
) {
    companion object {
        fun from(m: Map<*, *>?): LevelSpec? {
            if (m == null) return null
            fun d(k: String, default: Double) = (m[k] as Number?)?.toDouble() ?: default
            return LevelSpec(
                d("thresholdDb", -20.0), d("ratio", 3.0), d("makeupDb", 0.0),
                d("attackMs", 15.0), d("releaseMs", 250.0), d("limitDb", -1.0),
            )
        }

        /** Only the limiter, at [limitDb]. */
        fun limiter(limitDb: Double) = LevelSpec(0.0, 1.0, 0.0, 15.0, 250.0, limitDb, compress = false)
    }
}

/**
 * Evens out loud and quiet parts, as FFmpeg's "acompressor" (peak
 * detection, the channels linked) followed by "alimiter": one gain for
 * all channels of a moment, so the stereo picture stays put.
 */
class Leveler(private var spec: LevelSpec, rate: Int) {
    private var envelope = 0.0
    private var limitGain = 1.0
    private var attack = 0.0
    private var release = 0.0
    private var limitRelease = 0.0
    private var makeup = 1.0
    private var limit = 1.0

    init {
        configure(spec, rate)
    }

    fun configure(s: LevelSpec, rate: Int) {
        spec = s
        fun coeff(ms: Double) = exp(-1.0 / (ms.coerceAtLeast(0.1) * rate / 1000.0))
        attack = coeff(s.attackMs)
        release = coeff(s.releaseMs)
        limitRelease = coeff(50.0)
        makeup = 10.0.pow(s.makeupDb / 20)
        limit = 10.0.pow(s.limitDb / 20)
    }

    /** Levels one moment: [frame] holds a sample of each channel. */
    fun process(frame: DoubleArray, channels: Int) {
        var peak = 0.0
        for (c in 0 until channels) peak = max(peak, abs(frame[c]))
        var gain = 1.0
        if (spec.compress) {
            val k = if (peak > envelope) attack else release
            envelope = k * envelope + (1 - k) * peak
            val db = 20 * log10(envelope + 1e-12)
            val over = db - spec.thresholdDb
            val cut = if (over > 0) over * (1 - 1 / spec.ratio) else 0.0
            gain = 10.0.pow(-cut / 20) * makeup
        }
        // The limiter: down at once to keep the peak under the limit, back
        // up gently.
        val out = peak * gain
        val needed = if (out > limit) limit / out else 1.0
        limitGain = if (needed < limitGain) needed else limitRelease * limitGain + (1 - limitRelease) * needed
        val g = gain * limitGain
        for (c in 0 until channels) frame[c] *= g
    }

    fun clear() {
        envelope = 0.0
        limitGain = 1.0
    }
}

/** Just the [Leveler] (for the finished mix: its limiter). */
class LevelerProcessor(private val spec: LevelSpec) : BaseAudioProcessor() {
    private var leveler: Leveler? = null
    private var frame = DoubleArray(2)

    override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT &&
            inputAudioFormat.encoding != C.ENCODING_PCM_FLOAT
        ) {
            throw AudioProcessor.UnhandledAudioFormatException(inputAudioFormat)
        }
        return inputAudioFormat
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        val format = inputAudioFormat
        val channels = format.channelCount
        val isFloat = format.encoding == C.ENCODING_PCM_FLOAT
        val bytesPerFrame = channels * (if (isFloat) 4 else 2)
        val lv = leveler ?: Leveler(spec, format.sampleRate).also { leveler = it }
        if (frame.size < channels) frame = DoubleArray(channels)
        val out = replaceOutputBuffer(inputBuffer.remaining())
        inputBuffer.order(ByteOrder.nativeOrder())
        while (inputBuffer.remaining() >= bytesPerFrame) {
            for (c in 0 until channels) {
                frame[c] = if (isFloat) inputBuffer.float.toDouble() else inputBuffer.short / 32768.0
            }
            lv.process(frame, channels)
            for (c in 0 until channels) {
                val x = frame[c]
                if (isFloat) {
                    out.putFloat(x.toFloat())
                } else {
                    out.putShort(max(-32768, min(32767, (x * 32768).roundToInt())).toShort())
                }
            }
        }
        inputBuffer.position(inputBuffer.limit())
        out.flip()
    }

    override fun onFlush() {
        leveler?.clear()
    }

    override fun onReset() {
        leveler = null
    }
}

/**
 * Equalizer, then delay, then reverb, then the leveler, with the same maths as the Windows
 * version's FFmpeg filters: peaking bands from the Audio EQ Cookbook (as
 * FFmpeg's "equalizer"), and echoes as FFmpeg's "aecho" (the dry sound
 * plus delayed copies of it). The values can change while playing
 * ([update]), for the preview's sliders.
 */
class FxAudioProcessor(initial: FxSpec) : BaseAudioProcessor() {
    @Volatile private var spec: FxSpec = initial
    private var built: FxSpec? = null
    private var builtRate = 0

    // Per band: b0, b1, b2, a1, a2 (divided by a0); per band and channel:
    // the last two inputs and outputs.
    private var coeffs = Array(0) { DoubleArray(5) }
    private var state = Array(0) { DoubleArray(4) }
    private var stages = emptyList<EchoStage>()
    private var leveler: Leveler? = null
    private var frame = DoubleArray(2)

    fun update(s: FxSpec) {
        spec = s
    }

    override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT &&
            inputAudioFormat.encoding != C.ENCODING_PCM_FLOAT
        ) {
            throw AudioProcessor.UnhandledAudioFormatException(inputAudioFormat)
        }
        return inputAudioFormat
    }

    private fun rebuild(channels: Int, rate: Int) {
        val s = spec
        if (s === built && rate == builtRate && state.size == s.eq.size * channels) return
        built = s
        builtRate = rate
        coeffs = Array(s.eq.size) { i ->
            val (f, q, g) = Triple(s.eq[i][0], s.eq[i][1], s.eq[i][2])
            val a = 10.0.pow(g / 40)
            val w0 = 2 * Math.PI * f / rate
            val alpha = sin(w0) / (2 * q)
            val cw = cos(w0)
            val a0 = 1 + alpha / a
            doubleArrayOf(
                (1 + alpha * a) / a0,
                -2 * cw / a0,
                (1 - alpha * a) / a0,
                -2 * cw / a0,
                (1 - alpha / a) / a0,
            )
        }
        if (state.size != s.eq.size * channels) state = Array(s.eq.size * channels) { DoubleArray(4) }
        stages = listOf(s.delayTaps, s.reverbTaps).filter { it.isNotEmpty() }.map { taps ->
            EchoStage(taps.map { Math.round(it[0] * rate / 1000.0).toInt().coerceAtLeast(1) }.toIntArray(),
                taps.map { it[1] }.toDoubleArray(), channels)
        }
        // (Changed settings keep how loud it has just been.)
        val level = s.level
        leveler = when {
            level == null -> null
            leveler == null -> Leveler(level, rate)
            else -> leveler!!.also { it.configure(level, rate) }
        }
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        val format = inputAudioFormat
        val channels = format.channelCount
        val isFloat = format.encoding == C.ENCODING_PCM_FLOAT
        val bytesPerFrame = channels * (if (isFloat) 4 else 2)
        rebuild(channels, format.sampleRate)
        if (frame.size < channels) frame = DoubleArray(channels)
        val lv = leveler
        val out = replaceOutputBuffer(inputBuffer.remaining())
        inputBuffer.order(ByteOrder.nativeOrder())
        while (inputBuffer.remaining() >= bytesPerFrame) {
            for (c in 0 until channels) {
                var x = if (isFloat) inputBuffer.float.toDouble() else inputBuffer.short / 32768.0
                for (b in coeffs.indices) {
                    val k = coeffs[b]
                    val st = state[b * channels + c]
                    val y = k[0] * x + k[1] * st[0] + k[2] * st[1] - k[3] * st[2] - k[4] * st[3]
                    st[1] = st[0]; st[0] = x; st[3] = st[2]; st[2] = y
                    x = y
                }
                for (stage in stages) x = stage.process(c, x)
                frame[c] = x
            }
            lv?.process(frame, channels)
            for (c in 0 until channels) {
                val x = frame[c]
                if (isFloat) {
                    out.putFloat(x.toFloat())
                } else {
                    out.putShort(max(-32768, min(32767, (x * 32768).roundToInt())).toShort())
                }
            }
            for (stage in stages) stage.advance()
        }
        inputBuffer.position(inputBuffer.limit())
        out.flip()
    }

    override fun onFlush() {
        state.forEach { it.fill(0.0) }
        stages.forEach { it.clear() }
        leveler?.clear()
    }

    override fun onReset() {
        built = null
        leveler = null
        state = Array(0) { DoubleArray(4) }
        stages = emptyList()
    }

    /** One "aecho": the input plus delayed copies of it. */
    private class EchoStage(val delays: IntArray, val gains: DoubleArray, val channels: Int) {
        private val size = (delays.maxOrNull() ?: 1) + 1
        private val history = Array(channels) { DoubleArray(size) }
        private var pos = 0

        fun process(c: Int, x: Double): Double {
            val h = history[c]
            var y = x
            for (i in delays.indices) {
                y += gains[i] * h[(pos - delays[i] + size) % size]
            }
            h[pos] = x
            return y
        }

        fun advance() {
            pos = (pos + 1) % size
        }

        fun clear() {
            history.forEach { it.fill(0.0) }
            pos = 0
        }
    }
}

/** Pitch up or down without changing the length (and keeping the pitch
 * through any speed change). */
fun pitchProcessor(speed: Double, pitch: Double): List<AudioProcessor> {
    val p = pitch / speed
    if (Math.abs(p - 1.0) < 0.0001) return listOf()
    return listOf(SonicAudioProcessor().apply { setPitch(p.toFloat()) })
}

/** An ExoPlayer setup whose sound goes through [noise] and [fx] (preview
 * players). */
class FxRenderersFactory(
    context: Context,
    private val noise: NoiseReducer,
    private val fx: FxAudioProcessor,
) : DefaultRenderersFactory(context) {
    override fun buildAudioSink(
        context: Context,
        enableFloatOutput: Boolean,
        enableAudioOutputPlaybackParams: Boolean,
    ): AudioSink = DefaultAudioSink.Builder(context)
        .setAudioProcessors(arrayOf(noise, fx))
        .build()
}
