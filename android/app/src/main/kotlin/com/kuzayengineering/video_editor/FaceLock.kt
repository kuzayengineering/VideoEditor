package com.kuzayengineering.video_editor

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Matrix
import android.media.MediaMetadataRetriever
import android.net.Uri
import androidx.media3.effect.MatrixTransformation
import com.google.mediapipe.framework.image.BitmapImageBuilder
import com.google.mediapipe.tasks.core.BaseOptions
import com.google.mediapipe.tasks.vision.core.RunningMode
import com.google.mediapipe.tasks.vision.facelandmarker.FaceLandmarker
import java.io.File
import java.io.FileInputStream
import java.nio.channels.FileChannel
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * Face lock's moving window over one clip piece (worked out on the Flutter
 * side, Clip.facePath): at each time [t] (from the piece's start, timeline
 * time) the window's middle [x], [y] (fractions of the turned and cropped
 * picture, y from the top); the window is 1/[zoom] of the picture each way.
 */
class FaceLockPath(val t: LongArray, val x: FloatArray, val y: FloatArray, val zoom: Float) {
    fun at(timeUs: Long): Pair<Float, Float> {
        val n = t.size
        if (timeUs <= t[0]) return x[0] to y[0]
        if (timeUs >= t[n - 1]) return x[n - 1] to y[n - 1]
        var lo = 0
        var hi = n - 1
        while (hi - lo > 1) {
            val mid = (lo + hi) ushr 1
            if (t[mid] <= timeUs) lo = mid else hi = mid
        }
        val span = (t[hi] - t[lo]).toFloat()
        val k = if (span <= 0f) 0f else (timeUs - t[lo]) / span
        return (x[lo] + (x[hi] - x[lo]) * k) to (y[lo] + (y[hi] - y[lo]) * k)
    }

    companion object {
        fun from(m: Map<*, *>?): FaceLockPath? {
            if (m == null) return null
            val t = (m["t"] as List<*>?)?.map { (it as Number).toLong() } ?: return null
            val x = (m["x"] as List<*>?)?.map { (it as Number).toFloat() } ?: return null
            val y = (m["y"] as List<*>?)?.map { (it as Number).toFloat() } ?: return null
            if (t.isEmpty() || x.size != t.size || y.size != t.size) return null
            return FaceLockPath(
                t.toLongArray(), x.toFloatArray(), y.toFloatArray(),
                ((m["zoom"] as Number?)?.toFloat() ?: 1f).coerceIn(1f, 4f),
            )
        }
    }
}

/**
 * Moves and enlarges a clip's picture so the followed face stays steady.
 *
 * Media3 gives a clip's effects its frames' times counted from the start of
 * the whole layer (the same in the preview and in exports, and after the
 * speed change), so this piece's own time is that minus [startUs], where
 * the piece starts in its layer. [lengthUs]: the piece's length.
 */
class FaceLockEffect(
    private val path: FaceLockPath,
    private val startUs: Long,
    private val lengthUs: Long,
) : MatrixTransformation {
    private val matrix = Matrix()

    override fun getMatrix(presentationTimeUs: Long): Matrix {
        var u = presentationTimeUs - startUs
        // Times from the piece's own start instead (just in case).
        if (u < -500_000 || u > lengthUs + 500_000) u = presentationTimeUs
        val (x, y) = path.at(u)
        // In -1…1 picture space (y up): move the window's middle to the
        // middle and enlarge it to fill the picture.
        matrix.reset()
        matrix.setTranslate(-(2 * x - 1), -(1 - 2 * y))
        matrix.postScale(path.zoom, path.zoom)
        return matrix
    }
}

/**
 * Finds one person's face through part of a video, for face lock: about
 * 15 times a second, with Google's MediaPipe face finder (downloaded once,
 * run on the phone).
 *
 * The face to follow is the one nearest [tapX], [tapY] (fractions of the
 * upright picture) at the start, or the biggest; after that, the face
 * nearest to where it just was. When it can't be found for a moment
 * (turned away, covered), those moments are left out and the app bridges
 * them.
 */
object FaceTracker {
    @Volatile var progress = 0.0
        private set
    @Volatile private var stop = false

    fun cancel() {
        stop = true
    }

    private const val STEP_US = 1_000_000L / 15
    private const val READ_SIZE = 640

    /** Flat list: time (file µs), x, y, width, … per moment the face was found. */
    fun track(
        context: Context,
        source: String,
        fromUs: Long,
        toUs: Long,
        model: String,
        tapX: Double,
        tapY: Double,
    ): List<Double> {
        stop = false
        progress = 0.0
        val out = ArrayList<Double>()
        val r = MediaMetadataRetriever()
        var landmarker: FaceLandmarker? = null
        try {
            r.setDataSource(context, Uri.parse(source))
            val rotation = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull() ?: 0
            val rawW = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            val rawH = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            val buffer = FileInputStream(File(model)).use {
                it.channel.map(FileChannel.MapMode.READ_ONLY, 0, it.channel.size())
            }
            val finder = FaceLandmarker.createFromOptions(
                context,
                FaceLandmarker.FaceLandmarkerOptions.builder()
                    .setBaseOptions(BaseOptions.builder().setModelAssetBuffer(buffer).build())
                    .setRunningMode(RunningMode.VIDEO)
                    .setNumFaces(4)
                    .setMinFaceDetectionConfidence(0.4f)
                    .setMinFacePresenceConfidence(0.4f)
                    .setMinTrackingConfidence(0.4f)
                    .build(),
            ).also { landmarker = it }
            var last: DoubleArray? = null
            var lastUs = Long.MIN_VALUE
            val span = max(1L, toUs - fromUs)
            var t = fromUs
            while (t <= toUs) {
                if (stop) throw IllegalStateException("cancelled")
                progress = (t - fromUs).toDouble() / span
                val frame = r.getScaledFrameAtTime(
                    t, MediaMetadataRetriever.OPTION_CLOSEST, READ_SIZE, READ_SIZE,
                )
                if (frame != null) {
                    val turned = upright(frame, rotation, rawW, rawH)
                    // The face finder needs 8-bit colour.
                    val bmp = if (turned.config == Bitmap.Config.ARGB_8888) turned
                    else turned.copy(Bitmap.Config.ARGB_8888, false).also {
                        if (turned !== frame) turned.recycle()
                    }
                    val found = try {
                        finder.detectForVideo(BitmapImageBuilder(bmp).build(), t / 1000).faceLandmarks()
                    } finally {
                        if (bmp !== frame) bmp.recycle()
                        frame.recycle()
                    }
                    val faces = found.filter { it.size > 0 }.map { f ->
                        var sx = 0.0
                        var sy = 0.0
                        var minX = 1.0
                        var maxX = 0.0
                        for (p in f) {
                            sx += p.x()
                            sy += p.y()
                            minX = min(minX, p.x().toDouble())
                            maxX = max(maxX, p.x().toDouble())
                        }
                        doubleArrayOf(sx / f.size, sy / f.size, maxX - minX)
                    }
                    val chosen = pick(faces, last, t - lastUs, tapX, tapY)
                    if (chosen != null) {
                        out += t.toDouble()
                        out += chosen[0]
                        out += chosen[1]
                        out += chosen[2]
                        last = chosen
                        lastUs = t
                    }
                }
                t += STEP_US
            }
            progress = 1.0
            return out
        } finally {
            try {
                landmarker?.close()
            } catch (_: Throwable) {
            }
            r.release()
        }
    }

    /**
     * The followed face among [faces]: near where it last was (allowing for
     * more movement the longer it was gone), or at the start the one
     * nearest the tap, or the biggest.
     */
    private fun pick(
        faces: List<DoubleArray>,
        last: DoubleArray?,
        sinceUs: Long,
        tapX: Double,
        tapY: Double,
    ): DoubleArray? {
        if (faces.isEmpty()) return null
        if (last == null) {
            return if (tapX >= 0 && tapY >= 0) {
                faces.minByOrNull { hypot(it[0] - tapX, it[1] - tapY) }
            } else {
                faces.maxByOrNull { it[2] }
            }
        }
        val gone = sinceUs.toDouble() / 1_000_000
        val reach = last[2] * (0.6 + 1.5 * min(gone, 2.0))
        val best = faces.minByOrNull { hypot(it[0] - last[0], it[1] - last[1]) } ?: return null
        val d = hypot(best[0] - last[0], best[1] - last[1])
        val sizeOk = best[2] > last[2] * 0.5 && best[2] < last[2] * 2
        return if (d <= reach && sizeOk) best else null
    }

    /**
     * The frame the right way up. Newer phones hand it over already turned;
     * if it still has the file's stored shape, it's turned here.
     */
    private fun upright(frame: Bitmap, rotation: Int, rawW: Int, rawH: Int): Bitmap {
        val turn = ((rotation % 360) + 360) % 360
        if (turn == 0 || rawW <= 0 || rawH <= 0) return frame
        if (turn == 180) return frame
        val stored = (rawW > rawH) == (frame.width > frame.height) && abs(rawW - rawH) > 2
        if (!stored) return frame
        val m = Matrix().apply { postRotate(turn.toFloat()) }
        return Bitmap.createBitmap(frame, 0, 0, frame.width, frame.height, m, true)
    }
}
