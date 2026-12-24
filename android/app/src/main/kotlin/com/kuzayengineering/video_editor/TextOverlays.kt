package com.kuzayengineering.video_editor

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.media3.common.OverlaySettings
import androidx.media3.effect.TextOverlay
import android.text.SpannableString
import androidx.media3.effect.StaticOverlaySettings
import androidx.media3.effect.TextureOverlay
import kotlin.math.ceil
import kotlin.math.min
import kotlin.math.pow

/**
 * One text overlay for the export. The picture was drawn by the app (the
 * same drawing the preview shows); here it is placed and animated with the
 * same formulas as textFrameAt() in lib/model/text_spec.dart.
 */
data class TextLayer(
    val startUs: Long,
    val durationUs: Long,
    val x: Double,
    val y: Double,
    val animIn: String,
    val animInUs: Long,
    val animOut: String,
    val animOutUs: Long,
    val fullPath: String,
    val typewriterPaths: List<String>,
    val charCount: Int,
) {
    companion object {
        fun from(m: Map<String, Any?>) = TextLayer(
            startUs = (m["startUs"] as Number).toLong(),
            durationUs = (m["durationUs"] as Number).toLong(),
            x = (m["x"] as Number).toDouble(),
            y = (m["y"] as Number).toDouble(),
            animIn = m["animIn"] as String,
            animInUs = (m["animInUs"] as Number).toLong(),
            animOut = m["animOut"] as String,
            animOutUs = (m["animOutUs"] as Number).toLong(),
            fullPath = m["full"] as String,
            typewriterPaths = (m["typewriter"] as List<*>?)?.map { it as String } ?: emptyList(),
            charCount = (m["charCount"] as Number?)?.toInt() ?: 0,
        )
    }
}

private const val SLIDE = 0.12

private fun ease(p: Double): Double = 1 - (1 - p.coerceIn(0.0, 1.0)).pow(3)

private class Frame(var alpha: Double = 1.0, var dx: Double = 0.0, var dy: Double = 0.0,
                    var scale: Double = 1.0, var chars: Int? = null)

private fun frameAt(t: TextLayer, offsetUs: Long): Frame {
    val f = Frame()
    fun apply(a: String, p: Double, leaving: Boolean) {
        val e = ease(p)
        val sign = if (leaving) -1.0 else 1.0
        when (a) {
            "fade" -> f.alpha *= p
            "slideUp" -> { f.dy += sign * (1 - e) * SLIDE; f.alpha *= p }
            "slideDown" -> { f.dy -= sign * (1 - e) * SLIDE; f.alpha *= p }
            "slideLeft" -> { f.dx += sign * (1 - e) * SLIDE; f.alpha *= p }
            "slideRight" -> { f.dx -= sign * (1 - e) * SLIDE; f.alpha *= p }
            "pop" -> { f.scale *= 0.5 + 0.5 * e; f.alpha *= p }
            "typewriter" -> {
                val shown = ceil(t.charCount * p).toInt().coerceIn(0, t.charCount)
                f.chars = f.chars?.let { min(it, shown) } ?: shown
            }
        }
    }
    val inLen = if (t.animIn == "none") 0 else min(t.animInUs, t.durationUs / 2)
    val outLen = if (t.animOut == "none") 0 else min(t.animOutUs, t.durationUs / 2)
    if (inLen > 0 && offsetUs < inLen) apply(t.animIn, offsetUs.toDouble() / inLen, false)
    val fromEnd = t.durationUs - offsetUs
    if (outLen > 0 && fromEnd < outLen) {
        apply(t.animOut, (fromEnd.toDouble() / outLen).coerceIn(0.0, 1.0), true)
    }
    f.alpha = f.alpha.coerceIn(0.0, 1.0)
    return f
}

/** A text overlay that animates over time. */
/**
 * Our overlays draw their own pictures, but are TextOverlays to Media3: in
 * HDR videos it treats any other picture overlay as an "Ultra HDR" photo
 * (and fails on ours), while text overlays are brought to HDR brightness.
 */
private abstract class PictureOverlay : TextOverlay() {
    override fun getText(presentationTimeUs: Long) = SpannableString("")
}

/** In HDR: SDR white at "paper white" rather than the HDR maximum. */
private const val HDR_BRIGHTNESS = 0.5f

private class AnimatedTextOverlay(private val t: TextLayer) : PictureOverlay() {
    private val full: Bitmap = BitmapFactory.decodeFile(t.fullPath)
        ?: throw IllegalStateException("Text picture missing: ${t.fullPath}")
    private val steps = HashMap<Int, Bitmap>()

    private fun step(i: Int): Bitmap = steps.getOrPut(i) {
        BitmapFactory.decodeFile(t.typewriterPaths[i]) ?: full
    }

    override fun getBitmap(presentationTimeUs: Long): Bitmap {
        val offset = presentationTimeUs - t.startUs
        if (offset < 0 || offset >= t.durationUs) return full
        val chars = frameAt(t, offset).chars
        return if (chars != null && t.typewriterPaths.isNotEmpty()) {
            step(chars.coerceIn(0, t.typewriterPaths.size - 1))
        } else full
    }

    override fun getOverlaySettings(presentationTimeUs: Long): OverlaySettings {
        val offset = presentationTimeUs - t.startUs
        if (offset < 0 || offset >= t.durationUs) {
            return StaticOverlaySettings.Builder()
                .setAlphaScale(0f)
                .setHdrLuminanceMultiplier(HDR_BRIGHTNESS)
                .build()
        }
        val f = frameAt(t, offset)
        // Media3 places overlays in -1…1 coordinates with up as positive.
        val ax = (2 * (t.x + f.dx) - 1).toFloat().coerceIn(-1f, 1f)
        val ay = (1 - 2 * (t.y + f.dy)).toFloat().coerceIn(-1f, 1f)
        return StaticOverlaySettings.Builder()
            .setAlphaScale(f.alpha.toFloat())
            .setScale(f.scale.toFloat(), f.scale.toFloat())
            .setOverlayFrameAnchor(0f, 0f)
            .setBackgroundFrameAnchor(ax, ay)
            .setHdrLuminanceMultiplier(HDR_BRIGHTNESS)
            .build()
    }
}

/** Where a dip through black (or white) happens on the timeline. */
data class Dip(
    val startUs: Long,
    val durationUs: Long,
    val color: Int = android.graphics.Color.BLACK,
    /** 0: to the colour and back; 1: from it (the start); 2: to it (the end). */
    val shape: Int = 0,
) {
    /** How much of the colour covers the picture at [timeUs] (0 to 1). */
    fun amountAt(timeUs: Long): Float {
        if (timeUs < startUs || timeUs >= startUs + durationUs || durationUs <= 0) return 0f
        val p = (timeUs - startUs).toFloat() / durationUs
        return when (shape) {
            1 -> 1f - p
            2 -> p
            else -> 1f - kotlin.math.abs(2f * p - 1f)
        }
    }

    companion object {
        fun from(m: Map<*, *>) = Dip(
            (m["startUs"] as Number).toLong(),
            (m["durationUs"] as Number).toLong(),
            (m["color"] as Number?)?.toInt() ?: android.graphics.Color.BLACK,
            (m["shape"] as Number?)?.toInt() ?: 0,
        )
    }
}

/**
 * Dips through black or white: a layer of that colour over the whole
 * picture that thickens to solid at the middle of each transition and clears
 * again (the clips themselves were already trimmed to meet in the middle).
 */
private class DipOverlay(private val dips: List<Dip>) : PictureOverlay() {
    private val bitmaps = HashMap<Int, Bitmap>()
    private var size = androidx.media3.common.util.Size(2, 2)

    override fun configure(videoSize: androidx.media3.common.util.Size) {
        super.configure(videoSize)
        size = videoSize
        bitmaps.clear()
    }

    private fun active(timeUs: Long): Dip? =
        dips.lastOrNull { timeUs >= it.startUs && timeUs < it.startUs + it.durationUs }

    override fun getBitmap(presentationTimeUs: Long): Bitmap {
        val color = active(presentationTimeUs)?.color ?: android.graphics.Color.BLACK
        return bitmaps.getOrPut(color) {
            Bitmap.createBitmap(
                maxOf(2, size.width), maxOf(2, size.height), Bitmap.Config.ARGB_8888,
            ).apply { eraseColor(color) }
        }
    }

    override fun getOverlaySettings(presentationTimeUs: Long): OverlaySettings {
        var alpha = 0f
        for (d in dips) {
            val a = d.amountAt(presentationTimeUs)
            if (a > 0f) alpha = a
        }
        return StaticOverlaySettings.Builder()
            .setAlphaScale(alpha)
            .setHdrLuminanceMultiplier(HDR_BRIGHTNESS)
            .build()
    }
}

object TextOverlays {
    fun create(layers: List<TextLayer>, dips: List<Dip> = emptyList()): List<TextureOverlay> {
        val overlays = mutableListOf<TextureOverlay>()
        // The dip goes under the text, so titles stay visible through it.
        if (dips.isNotEmpty()) overlays += DipOverlay(dips)
        overlays += layers.map { AnimatedTextOverlay(it) }
        return overlays
    }
}
