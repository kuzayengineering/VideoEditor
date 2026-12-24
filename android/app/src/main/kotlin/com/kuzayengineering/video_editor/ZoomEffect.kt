package com.kuzayengineering.video_editor

import android.graphics.Matrix
import androidx.media3.effect.MatrixTransformation

/** The part of the canvas shown: [left], [top] and [size] as fractions of it. */
data class ZoomRect(val left: Double, val top: Double, val size: Double) {
    companion object {
        fun from(m: Map<*, *>?) = ZoomRect(
            (m?.get("left") as Number?)?.toDouble() ?: 0.0,
            (m?.get("top") as Number?)?.toDouble() ?: 0.0,
            ((m?.get("size") as Number?)?.toDouble() ?: 1.0).coerceIn(0.05, 1.0),
        )
    }
}

/** A piece of the custom zooms: from [from] to [to] between its times. */
data class ZoomSpan(val startUs: Long, val endUs: Long, val from: ZoomRect, val to: ZoomRect) {
    companion object {
        fun from(m: Map<*, *>) = ZoomSpan(
            (m["startUs"] as Number).toLong(),
            (m["endUs"] as Number).toLong(),
            ZoomRect.from(m["from"] as Map<*, *>?),
            ZoomRect.from(m["to"] as Map<*, *>?),
        )
    }
}

/**
 * The custom zoom transition: the finished picture (in timeline time) is
 * zoomed into part of itself, easing in and out, the same maths as the
 * app's preview (Project.zoomSpans / zoomFrom).
 */
class ZoomEffect(private val spans: List<ZoomSpan>) : MatrixTransformation {
    private val matrix = Matrix()

    private fun rectAt(timeUs: Long): ZoomRect? {
        for (z in spans) {
            if (timeUs < z.startUs || timeUs >= z.endUs) continue
            val len = z.endUs - z.startUs
            val t = if (len <= 0) 1.0 else (timeUs - z.startUs).toDouble() / len
            val e = t * t * (3 - 2 * t)
            return ZoomRect(
                z.from.left + (z.to.left - z.from.left) * e,
                z.from.top + (z.to.top - z.from.top) * e,
                z.from.size + (z.to.size - z.from.size) * e,
            )
        }
        return null
    }

    override fun getMatrix(presentationTimeUs: Long): Matrix {
        matrix.reset()
        val r = rectAt(presentationTimeUs) ?: return matrix
        if (r.size >= 0.9995) return matrix
        // In -1…1 picture space (y up): move the part's centre to the middle
        // and enlarge it to fill the picture.
        val cx = (2 * (r.left + r.size / 2) - 1).toFloat()
        val cy = (1 - 2 * (r.top + r.size / 2)).toFloat()
        val k = (1 / r.size).toFloat()
        matrix.setTranslate(-cx, -cy)
        matrix.postScale(k, k)
        return matrix
    }

    override fun isNoOp(inputWidth: Int, inputHeight: Int): Boolean = spans.isEmpty()
}
