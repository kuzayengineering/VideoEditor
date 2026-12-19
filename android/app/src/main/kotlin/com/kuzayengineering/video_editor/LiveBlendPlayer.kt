package com.kuzayengineering.video_editor

import android.content.Context
import android.graphics.SurfaceTexture
import android.net.Uri
import android.opengl.EGL14
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES20
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.view.Choreographer
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.media3.common.C
import androidx.media3.common.GlTextureInfo
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.util.GlProgram
import androidx.media3.common.util.GlUtil
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.SeekParameters
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * The preview with transitions mixed live: two players
 * play the timeline side by side, layer A holding each clip with its end
 * and layer B each clip with its start (the same layers the export mixes),
 * and our own drawing code shows A, or during a transition both mixed by
 * the transition's picture (the export's own shaders, [TransitionBlender]).
 *
 * Each layer is fitted to the picture with bars and given its filter on
 * the way. HDR clips stay HDR (the screen is drawn in HLG once one shows).
 * Only used when every piece plays as is or with just a filter (Flutter
 * checks; see liveBlendable): other effects use the slower ways.
 */
class LiveBlendPlayer(
    private val context: Context,
    /** Called (on the main thread) if live mixing can't work on this phone. */
    private val onFailed: () -> Unit = {},
) {
    private val main = Handler(Looper.getMainLooper())

    val a: ExoPlayer = ExoPlayer.Builder(
        context,
        DefaultRenderersFactory(context).experimentalSetEnableMediaCodecVideoRendererPrewarming(true),
    ).build()

    /** Silent: the sound comes from layer A. */
    val b: ExoPlayer = ExoPlayer.Builder(context).build().apply {
        volume = 0f
        trackSelectionParameters = trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, true)
            .build()
    }

    private var segA: List<Segment> = emptyList()
    private var segB: List<Segment> = emptyList()
    private var startsA = LongArray(0)
    private var startsB = LongArray(0)
    @Volatile private var windows: List<Blend> = emptyList()
    @Volatile private var gradesA: List<Segment> = emptyList()
    @Volatile private var gradesB: List<Segment> = emptyList()

    /** What the drawing needs from the players (read on the main thread). */
    private class Snapshot(
        val posUs: Long,
        val atNs: Long,
        val playing: Boolean,
        val indexA: Int,
        val indexB: Int,
    )

    @Volatile private var snap = Snapshot(0, 0, false, 0, 0)
    @Volatile private var sizeA = floatArrayOf(16f, 9f)
    @Volatile private var sizeB = floatArrayOf(16f, 9f)
    @Volatile private var fullA = false
    @Volatile private var fullB = false
    @Volatile private var hdrA = false
    @Volatile private var hdrB = false
    /** HDR has been seen: the screen is drawn in HLG from then on. */
    @Volatile private var hdrWanted = false
    private var released = false

    // --- Drawing (all on [gl]'s thread) ---------------------------------
    private val glThread = HandlerThread("live-preview").apply { start() }
    private val gl = Handler(glThread.looper)
    private var display: EGLDisplay? = null
    private var eglContext: EGLContext? = null
    private var placeholder: EGLSurface? = null
    /** The one drawing format used for everything (some phones refuse to
     * draw into a screen made in a different format from the context). */
    private var eglConfig: android.opengl.EGLConfig? = null
    private var hlgScreen = false
    private var texA = 0
    private var texB = 0
    private var stA: SurfaceTexture? = null
    private var stB: SurfaceTexture? = null
    private val matA = FloatArray(16)
    private val matB = FloatArray(16)
    private var windowSurface: Surface? = null
    private var eglWindow: EGLSurface? = null
    private var winW = 0
    private var winH = 0
    private var outHlg = false
    private var fboA: GlTextureInfo? = null
    private var fboB: GlTextureInfo? = null
    private var layerProgram: GlProgram? = null
    private var yuvProgram: GlProgram? = null
    private var yuvChecked: Boolean? = null

    private fun yuvSupported(): Boolean =
        yuvChecked ?: (try {
            GlUtil.isYuvTargetExtensionSupported()
        } catch (_: Throwable) {
            false
        }).also { yuvChecked = it }
    /** A picture has arrived from that player (until then its texture is
     * empty, and some phones refuse to read an empty one). */
    private var gotA = false
    private var gotB = false

    /** Where layer B waits (paused) for the next transition, or -1. */
    private var parkedAtUs = -1L
    private var blender: TransitionBlender? = null
    private var blenderFor: List<Blend>? = null
    private var drawPosted = false
    private var broken = false

    /** Every screen refresh: where the players are, kept in step. */
    private val tick = object : Choreographer.FrameCallback {
        override fun doFrame(frameTimeNanos: Long) {
            if (released) return
            update()
            Choreographer.getInstance().postFrameCallback(this)
        }
    }

    init {
        val ready = CountDownLatch(1)
        var surfaces: Pair<Surface, Surface>? = null
        gl.post {
            try {
                surfaces = setUpGl()
            } catch (e: Throwable) {
                Log.e(TAG, "live preview: GL set-up failed", e)
                EffectStatus.fail("The live preview", e)
                broken = true
                main.post { onFailed() }
            }
            ready.countDown()
        }
        ready.await(5, TimeUnit.SECONDS)
        surfaces?.let { (sa, sb) ->
            a.setVideoSurface(sa)
            b.setVideoSurface(sb)
        }
        a.addListener(object : Player.Listener {
            override fun onVideoSizeChanged(videoSize: VideoSize) {
                if (videoSize.width > 0 && videoSize.height > 0) {
                    sizeA = floatArrayOf(videoSize.width * videoSize.pixelWidthHeightRatio, videoSize.height.toFloat())
                    requestDraw()
                }
            }
        })
        b.addListener(object : Player.Listener {
            override fun onVideoSizeChanged(videoSize: VideoSize) {
                if (videoSize.width > 0 && videoSize.height > 0) {
                    sizeB = floatArrayOf(videoSize.width * videoSize.pixelWidthHeightRatio, videoSize.height.toFloat())
                    requestDraw()
                }
            }
        })
        Choreographer.getInstance().postFrameCallback(tick)
    }

    private fun update() {
        val ia = a.currentMediaItemIndex.coerceIn(0, maxOf(0, startsA.size - 1))
        val ib = b.currentMediaItemIndex.coerceIn(0, maxOf(0, startsB.size - 1))
        val posA = (startsA.getOrElse(ia) { 0L }) + a.currentPosition * 1000
        snap = Snapshot(posA, System.nanoTime(), a.isPlaying, ia, ib)
        hdrA = isHdr(a, hdrA)
        hdrB = isHdr(b, hdrB)
        a.videoFormat?.let { fullA = it.colorInfo?.colorRange == C.COLOR_RANGE_FULL }
        b.videoFormat?.let { fullB = it.colorInfo?.colorRange == C.COLOR_RANGE_FULL }
        if ((hdrA || hdrB) && !hdrWanted) {
            hdrWanted = true
            gl.post { remakeWindow() }
        }
        // Layer B only plays around transitions (from a moment before
        // each one): the rest of the time it waits, paused, at the start of
        // that run-up, so the phone decodes one video, not two at once.
        // While playing it follows A; it is only corrected before the
        // transition itself (a jump shows as a short stall).
        if (startsB.isNotEmpty() && a.playWhenReady) {
            val near = windows.any { posA >= it.startUs - RUN_UP_US && posA < it.startUs + it.durationUs }
            if (near) {
                parkedAtUs = -1L
                if (!b.playWhenReady) b.play()
                val posB = startsB[ib] + b.currentPosition * 1000
                if (Math.abs(posA - posB) > 60_000 && !nearWindow(posA, 400_000)) {
                    seekLayerB(posA + 30_000)
                }
            } else {
                if (b.playWhenReady) b.pause()
                val next = windows.filter { it.startUs > posA }.minByOrNull { it.startUs }
                if (next != null) {
                    val at = maxOf(0L, next.startUs - RUN_UP_US)
                    if (at != parkedAtUs) {
                        parkedAtUs = at
                        b.setSeekParameters(SeekParameters.EXACT)
                        seekLayerB(at)
                    }
                }
            }
        }
    }

    /**
     * Whether [p]'s picture is HDR. Between clips the player briefly has no
     * picture format; the last answer is kept then ([last]), or the picture
     * would be drawn as SDR for a moment, which shows as HDR flickering.
     */
    private fun isHdr(p: ExoPlayer, last: Boolean): Boolean {
        val format = p.videoFormat ?: return last
        val t = format.colorInfo?.colorTransfer
        return t == C.COLOR_TRANSFER_HLG || t == C.COLOR_TRANSFER_ST2084
    }

    private fun nearWindow(t: Long, marginUs: Long) =
        windows.any { t >= it.startUs - marginUs && t < it.startUs + it.durationUs + marginUs }

    // --- Timeline -----------------------------------------------------------

    fun setTimeline(layerA: List<Segment>, layerB: List<Segment>, blends: List<Blend>, keepUs: Long) {
        segA = layerA
        segB = layerB
        gradesA = layerA
        gradesB = layerB
        startsA = starts(layerA)
        startsB = starts(layerB)
        windows = blends
        val keep = keepUs.coerceAtLeast(0)
        val (ia, oa) = locate(startsA, layerA, keep)
        val (ib, ob) = locate(startsB, layerB, keep)
        parkedAtUs = -1L
        a.setMediaItems(items(layerA), ia, oa)
        b.setMediaItems(items(layerB), ib, ob)
        a.prepare()
        b.prepare()
        requestDraw()
    }

    private fun starts(list: List<Segment>): LongArray {
        val out = LongArray(list.size)
        var t = 0L
        list.forEachIndexed { i, s ->
            out[i] = t
            t += s.timelineUs
        }
        return out
    }

    private fun items(list: List<Segment>) = list.map { s ->
        MediaItem.Builder()
            .setUri(Uri.parse(s.source))
            .setClippingConfiguration(
                MediaItem.ClippingConfiguration.Builder()
                    .setStartPositionMs(s.inUs / 1000)
                    .setEndPositionMs(s.outUs / 1000)
                    .build()
            )
            .build()
    }

    private fun locate(starts: LongArray, list: List<Segment>, timeUs: Long): Pair<Int, Long> {
        if (list.isEmpty()) return 0 to 0L
        var i = starts.indexOfLast { it <= timeUs }
        if (i < 0) i = 0
        val offset = (timeUs - starts[i]).coerceIn(0, list[i].lengthUs)
        return i to offset / 1000
    }

    private fun seekLayerB(timeUs: Long) {
        if (segB.isEmpty()) return
        val (i, off) = locate(startsB, segB, timeUs)
        b.seekTo(i, off)
    }

    fun play() {
        a.play()
        // Layer B starts when a transition is near (see update).
    }

    fun pause() {
        a.pause()
        b.pause()
    }

    fun seek(timeUs: Long, exact: Boolean, toleranceUs: Long) {
        if (segA.isEmpty()) return
        val params = if (exact || toleranceUs <= 0) SeekParameters.EXACT
        else SeekParameters(toleranceUs, toleranceUs)
        a.setSeekParameters(params)
        // Layer B always lands on its exact frame (it is only seen during
        // transitions, where both must match).
        b.setSeekParameters(SeekParameters.EXACT)
        val (i, off) = locate(startsA, segA, timeUs)
        a.seekTo(i, off)
        parkedAtUs = -1L
        seekLayerB(timeUs)
    }

    fun positionUs(): Long {
        if (segA.isEmpty()) return 0
        val i = a.currentMediaItemIndex.coerceIn(0, startsA.size - 1)
        return startsA[i] + a.currentPosition * 1000
    }

    fun setScrubbing(on: Boolean) {
        a.setScrubbingModeEnabled(on)
        b.setScrubbingModeEnabled(on)
    }

    fun setVolume(v: Float) {
        a.volume = v
    }

    /** New filter values (see LiveGrades): redraw. */
    fun gradesChanged() = requestDraw()

    // --- The screen ---------------------------------------------------------

    private var view: SurfaceView? = null
    private val holderCallback = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) {}

        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
            val s = holder.surface
            gl.post { setWindow(s, width, height) }
        }

        override fun surfaceDestroyed(holder: SurfaceHolder) {
            onGlAndWait { dropWindow() }
        }
    }

    fun attach(v: SurfaceView) {
        view = v
        v.holder.addCallback(holderCallback)
        val s = v.holder.surface
        if (s != null && s.isValid) {
            val f = v.holder.surfaceFrame
            gl.post { setWindow(s, f.width(), f.height()) }
        }
    }

    fun detach(v: SurfaceView) {
        if (view !== v) return
        v.holder.removeCallback(holderCallback)
        onGlAndWait { dropWindow() }
        view = null
    }

    fun release() {
        if (released) return
        released = true
        Choreographer.getInstance().removeFrameCallback(tick)
        view?.let { detach(it) }
        a.release()
        b.release()
        onGlAndWait {
            try {
                dropWindow()
                layerProgram?.delete()
                yuvProgram?.delete()
                blender?.release()
                fboA?.release()
                fboB?.release()
                stA?.release()
                stB?.release()
                if (texA != 0) GLES20.glDeleteTextures(2, intArrayOf(texA, texB), 0)
                display?.let { d ->
                    EGL14.eglMakeCurrent(d, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
                    placeholder?.let { EGL14.eglDestroySurface(d, it) }
                    eglContext?.let { EGL14.eglDestroyContext(d, it) }
                }
            } catch (e: Throwable) {
                Log.w(TAG, "live preview: release", e)
            }
        }
        glThread.quitSafely()
    }

    private fun onGlAndWait(work: () -> Unit) {
        if (Looper.myLooper() == glThread.looper) {
            work()
            return
        }
        val done = CountDownLatch(1)
        gl.post {
            try {
                work()
            } finally {
                done.countDown()
            }
        }
        done.await(3, TimeUnit.SECONDS)
    }

    private fun requestDraw() {
        gl.post { drawNow() }
    }

    // --- GL thread ----------------------------------------------------------

    private fun setUpGl(): Pair<Surface, Surface> {
        val d = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val version = IntArray(2)
        if (!EGL14.eglInitialize(d, version, 0, version, 1)) error("EGL could not start")
        display = d
        // 10 bits a colour if the phone has it (HDR), else 8; the same
        // format for the context, the placeholder and the screen.
        fun choose(bits: Int, alpha: Int): android.opengl.EGLConfig? {
            val attribs = intArrayOf(
                EGL14.EGL_RED_SIZE, bits,
                EGL14.EGL_GREEN_SIZE, bits,
                EGL14.EGL_BLUE_SIZE, bits,
                EGL14.EGL_ALPHA_SIZE, alpha,
                EGL14.EGL_RENDERABLE_TYPE, 0x40, // EGL_OPENGL_ES3_BIT_KHR
                EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT or EGL14.EGL_PBUFFER_BIT,
                EGL14.EGL_NONE,
            )
            val configs = arrayOfNulls<android.opengl.EGLConfig>(1)
            val count = IntArray(1)
            return if (EGL14.eglChooseConfig(d, attribs, 0, configs, 0, 1, count, 0) && count[0] > 0) {
                configs[0]
            } else {
                null
            }
        }
        val config = choose(10, 2) ?: choose(8, 8) ?: error("No drawing format")
        eglConfig = config
        val extensions = EGL14.eglQueryString(d, EGL14.EGL_EXTENSIONS) ?: ""
        hlgScreen = extensions.contains("EGL_EXT_gl_colorspace_bt2020_hlg")
        val ctx = EGL14.eglCreateContext(
            d, config, EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE), 0,
        )
        if (ctx == null || ctx == EGL14.EGL_NO_CONTEXT) error("EGL context failed")
        eglContext = ctx
        val ph = EGL14.eglCreatePbufferSurface(
            d, config, intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0,
        )
        placeholder = ph
        if (!EGL14.eglMakeCurrent(d, ph, ph, ctx)) error("EGL make current failed")
        texA = GlUtil.createExternalTexture()
        texB = GlUtil.createExternalTexture()
        val sa = SurfaceTexture(texA).apply {
            setOnFrameAvailableListener({
                gotA = true
                scheduleDraw()
            }, gl)
        }
        val sb = SurfaceTexture(texB).apply {
            setOnFrameAvailableListener({
                gotB = true
                scheduleDraw()
            }, gl)
        }
        stA = sa
        stB = sb
        android.opengl.Matrix.setIdentityM(matA, 0)
        android.opengl.Matrix.setIdentityM(matB, 0)
        return Surface(sa) to Surface(sb)
    }

    /** New frames: one draw for however many arrived together. */
    private fun scheduleDraw() {
        if (drawPosted) return
        drawPosted = true
        gl.post {
            drawPosted = false
            drawNow()
        }
    }

    private fun setWindow(s: Surface, w: Int, h: Int) {
        if (released || broken) return
        if (s !== windowSurface || eglWindow == null) {
            dropWindow()
            windowSurface = s
            makeWindow()
        }
        if (w != winW || h != winH) {
            winW = w
            winH = h
            makeFbos()
        }
        drawNow()
    }

    private fun makeWindow() {
        val s = windowSurface ?: return
        val d = display ?: return
        if (!s.isValid) return
        val config = eglConfig ?: return
        outHlg = false
        var w: EGLSurface? = null
        if (hdrWanted && hlgScreen) {
            // EGL_GL_COLORSPACE_KHR = EGL_GL_COLORSPACE_BT2020_HLG_EXT
            w = EGL14.eglCreateWindowSurface(
                d, config, s, intArrayOf(0x309D, 0x3540, EGL14.EGL_NONE), 0,
            )
            if (w != null && w != EGL14.EGL_NO_SURFACE) outHlg = true else w = null
        }
        if (w == null) {
            w = EGL14.eglCreateWindowSurface(d, config, s, intArrayOf(EGL14.EGL_NONE), 0)
            if (w == EGL14.EGL_NO_SURFACE) {
                Log.e(TAG, "live preview: no screen (EGL error ${EGL14.eglGetError()})")
                w = null
            }
        }
        eglWindow = w
    }

    private fun remakeWindow() {
        if (eglWindow == null || outHlg == hdrWanted) return
        val s = windowSurface
        dropWindow()
        windowSurface = s
        makeWindow()
        makeFbos()
        drawNow()
    }

    private fun dropWindow() {
        val d = display ?: return
        eglWindow?.let {
            try {
                val c = eglContext
                val ph = placeholder
                if (c != null && ph != null) EGL14.eglMakeCurrent(d, ph, ph, c)
                EGL14.eglDestroySurface(d, it)
            } catch (e: Throwable) {
                Log.w(TAG, "live preview: drop screen", e)
            }
        }
        eglWindow = null
        windowSurface = null
    }

    private fun makeFbos() {
        if (winW <= 0 || winH <= 0) return
        fboA?.release()
        fboB?.release()
        fboA = fbo()
        fboB = fbo()
    }

    private fun fbo(): GlTextureInfo {
        // 10 bits a colour for HDR (no banding in skies), 8 otherwise.
        val id = GlUtil.createTexture(winW, winH, /* useHighPrecisionColorComponents= */ outHlg)
        return GlTextureInfo(id, GlUtil.createFboForTexture(id), -1, winW, winH)
    }

    private fun drawNow() {
        if (released || broken) return
        // The newest frames (each must be taken, or its player stalls).
        try {
            stA?.updateTexImage()
            stA?.getTransformMatrix(matA)
            stB?.updateTexImage()
            stB?.getTransformMatrix(matB)
        } catch (e: Throwable) {
            return
        }
        val surface = eglWindow ?: return
        val d = display ?: return
        val c = eglContext ?: return
        val fa = fboA ?: return
        val fb = fboB ?: return
        try {
            if (!EGL14.eglMakeCurrent(d, surface, surface, c)) {
                error("Error making the screen current, EGL error 0x${Integer.toHexString(EGL14.eglGetError())}")
            }
            GLES20.glViewport(0, 0, winW, winH)
            // Forget any earlier, already-handled error, so a failure below
            // is reported at the step that caused it.
            drainGlErrors()
            val s = snap
            val t = s.posUs + if (s.playing) (System.nanoTime() - s.atNs) / 1000 else 0L
            val inWindow = windows.any { t >= it.startUs && t < it.startUs + it.durationUs }
            step("the first picture") {
                drawLayerSafely(gotA, texA, matA, sizeA, hdrA, fullA, gradesA.getOrNull(s.indexA), fa)
            }
            if (inWindow) {
                step("the second picture") {
                    drawLayerSafely(gotB, texB, matB, sizeB, hdrB, fullB, gradesB.getOrNull(s.indexB), fb)
                }
            }
            val w = windows
            val blend = blender.takeIf { blenderFor === w } ?: run {
                blender?.release()
                TransitionBlender(w).also {
                    blender = it
                    blenderFor = w
                }
            }
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
            GLES20.glViewport(0, 0, winW, winH)
            step("mixing the two") {
                blend.draw(arrayOf(fa, if (inWindow) fb else fa), t, winW, winH, outHlg)
            }
            EGL14.eglSwapBuffers(d, surface)
        } catch (e: Throwable) {
            Log.e(TAG, "live preview: draw", e)
            EffectStatus.fail("The live preview", e)
            broken = true
            main.post { onFailed() }
        }
    }

    private fun drainGlErrors() {
        var n = 0
        while (GLES20.glGetError() != GLES20.GL_NO_ERROR && n++ < 10) {}
    }

    /** Runs one drawing step; a failure says which step it was. */
    private fun step(name: String, work: () -> Unit) {
        try {
            work()
        } catch (e: Throwable) {
            Log.e(TAG, "live preview: $name", e)
            // (No cause attached: the message shown names the step.)
            throw IllegalStateException("$name, ${e.message}")
        }
    }

    /**
     * [drawLayer], with two safety nets: a player that hasn't sent a
     * picture yet gives black; and if reading HDR pictures the precise way
     * fails on this phone, the driver's own way is used from then on.
     */
    private fun drawLayerSafely(
        got: Boolean,
        tex: Int,
        mat: FloatArray,
        size: FloatArray,
        hdr: Boolean,
        fullRange: Boolean,
        seg: Segment?,
        target: GlTextureInfo,
    ) {
        if (!got) {
            GlUtil.focusFramebufferUsingCurrentContext(target.fboId, target.width, target.height)
            GLES20.glClearColor(0f, 0f, 0f, 1f)
            GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
            return
        }
        try {
            drawLayer(tex, mat, size, hdr, fullRange, seg, target)
        } catch (e: Throwable) {
            if (!(hdr && yuvSupported())) throw e
            Log.w(TAG, "live preview: precise HDR reading failed, using the driver's", e)
            drainGlErrors()
            yuvChecked = false
            drawLayer(tex, mat, size, hdr, fullRange, seg, target)
        }
    }

    /** One layer into [target]: fitted with bars, its filter, its colours
     * matched to the screen (SDR in an HDR picture, or the other way). */
    private fun drawLayer(
        tex: Int,
        mat: FloatArray,
        size: FloatArray,
        hdr: Boolean,
        fullRange: Boolean,
        seg: Segment?,
        target: GlTextureInfo,
    ) {
        // HDR pictures: read as the raw YUV numbers and turned into colours
        // with HDR's own (BT.2020) formula, as Media3 does. Left to the
        // graphics driver they came out with the ordinary-video formula:
        // dull and greenish.
        var yuv = hdr && yuvSupported()
        if (yuv && yuvProgram == null) {
            yuvProgram = try {
                GlProgram(LAYER_VERTEX_ES3, LAYER_FRAGMENT_YUV).also {
                    it.setBufferAttribute(
                        "aFramePosition",
                        GlUtil.getNormalizedCoordinateBounds(),
                        GlUtil.HOMOGENEOUS_COORDINATE_VECTOR_SIZE,
                    )
                }
            } catch (e: Throwable) {
                // This phone can't: the driver's own colours instead.
                Log.w(TAG, "live preview: YUV reading not available", e)
                yuvChecked = false
                yuv = false
                null
            }
        }
        val p = if (yuv) {
            yuvProgram!!
        } else {
            layerProgram ?: GlProgram(LAYER_VERTEX, LAYER_FRAGMENT).also {
                it.setBufferAttribute(
                    "aFramePosition",
                    GlUtil.getNormalizedCoordinateBounds(),
                    GlUtil.HOMOGENEOUS_COORDINATE_VECTOR_SIZE,
                )
                layerProgram = it
            }
        }
        GlUtil.focusFramebufferUsingCurrentContext(target.fboId, target.width, target.height)
        GLES20.glDisable(GLES20.GL_BLEND)
        p.use()
        p.setSamplerTexIdUniform("uTex", tex, 0)
        p.setFloatsUniform("uMat", mat)
        // Fitted inside the picture, bars either side.
        val va = size[0] / size[1]
        val ca = target.width.toFloat() / target.height
        val rect = if (va > ca) {
            val h = ca / va
            floatArrayOf(0f, (1f - h) / 2f, 1f, (1f + h) / 2f)
        } else {
            val w = va / ca
            floatArrayOf((1f - w) / 2f, 0f, (1f + w) / 2f, 1f)
        }
        p.setFloatsUniform("uRect", rect)
        if (yuv) {
            p.setFloatsUniform("uYuvToRgb", if (fullRange) BT2020_FULL else BT2020_LIMITED)
            p.setFloatsUniform(
                "uYuvOffset",
                if (fullRange) floatArrayOf(0f, 0.5f, 0.5f) else floatArrayOf(0.0625f, 0.5f, 0.5f),
            )
        }
        p.setIntUniform("uConvert", if (outHlg && !hdr) 1 else if (!outHlg && hdr) 2 else 0)
        p.setIntUniform("uTransfer", 0)
        val g = seg?.let { s -> s.clipId?.let { LiveGrades.get(it) } ?: s.grade?.map { it.toFloat() }?.toFloatArray() }
        fun v(i: Int) = g?.getOrNull(i) ?: 0f
        p.setFloatUniform("uBrightness", v(0))
        p.setFloatUniform("uContrast", v(1))
        p.setFloatUniform("uSaturation", v(2))
        p.setFloatUniform("uWarmth", v(3))
        p.setFloatUniform("uTint", v(4))
        p.setFloatUniform("uFade", v(5))
        p.setFloatUniform("uShadows", v(6))
        p.setFloatUniform("uHighlights", v(7))
        p.setFloatUniform("uHdr", v(8))
        p.setFloatUniform("uBlack", v(9))
        p.setFloatUniform("uWhite", v(10))
        p.bindAttributesAndUniforms()
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GlUtil.checkGlError()
    }

    companion object {
        private const val TAG = "LiveBlendPlayer"

        /** Layer B starts playing this long before each transition. */
        private const val RUN_UP_US = 1_200_000L

        const val LAYER_VERTEX = """#version 100
attribute vec4 aFramePosition;
varying vec2 vUv;
void main() {
  gl_Position = aFramePosition;
  vUv = vec2(aFramePosition.x * 0.5 + 0.5, aFramePosition.y * 0.5 + 0.5);
}
"""

        /** BT.2020 YUV to RGB (column by column), as Media3 uses. */
        private val BT2020_LIMITED = floatArrayOf(
            1.1689f, 1.1689f, 1.1689f, 0.0f, -0.1881f, 2.1502f, 1.6853f, -0.6530f, 0.0f,
        )
        private val BT2020_FULL = floatArrayOf(
            1.0f, 1.0f, 1.0f, 0.0f, -0.1646f, 1.8814f, 1.4746f, -0.5714f, 0.0f,
        )

        const val LAYER_VERTEX_ES3 = """#version 300 es
in vec4 aFramePosition;
out vec2 vUv;
void main() {
  gl_Position = aFramePosition;
  vUv = vec2(aFramePosition.x * 0.5 + 0.5, aFramePosition.y * 0.5 + 0.5);
}
"""

        /** The filter shader, reading the player's picture (external
         * texture) fitted into the frame, with colour matching added. */
        val LAYER_FRAGMENT: String = GRADE_FRAGMENT
            .replace(
                "#version 100\n",
                "#version 100\n#extension GL_OES_EGL_image_external : require\n",
            )
            .replace(
                "uniform sampler2D uTex;",
                "uniform samplerExternalOES uTex;\nuniform mat4 uMat;\nuniform vec4 uRect;\nuniform int uConvert;",
            )
            .replace(
                "void main() {",
                """
// SDR (BT.709) into the HLG (BT.2020) picture, white at HLG's reference
// white; or HLG into an SDR picture, highlights rolled off.
float hlgOetf(float e) {
  e = max(e, 0.0);
  return e <= 1.0 / 12.0 ? sqrt(3.0 * e) : HA * log(12.0 * e - HB) + HC;
}
float hlgInverse(float s) {
  s = clamp(s, 0.0, 1.0);
  return s <= 0.5 ? s * s / 3.0 : (HB + exp((s - HC) / HA)) / 12.0;
}
vec3 matchColors(vec3 c) {
  if (uConvert == 1) {
    vec3 l = pow(clamp(c, 0.0, 1.0), vec3(2.4));
    l = mat3(0.6274, 0.0691, 0.0164, 0.3293, 0.9195, 0.0880, 0.0433, 0.0114, 0.8956) * l;
    l *= 0.2647;
    return vec3(hlgOetf(l.r), hlgOetf(l.g), hlgOetf(l.b));
  } else if (uConvert == 2) {
    vec3 l = vec3(hlgInverse(c.r), hlgInverse(c.g), hlgInverse(c.b)) / 0.2647;
    l = mat3(1.6605, -0.1246, -0.0182, -0.5876, 1.1329, -0.1006, -0.0728, -0.0083, 1.1187) * l;
    l = max(l, 0.0);
    vec3 over = max(l - 0.8, 0.0);
    l = min(l, 0.8) + 0.2 * over / (over + 0.6);
    return pow(l, vec3(1.0 / 2.4));
  }
  return c;
}

void main() {""",
            )
            .replace(
                "vec4 lin = texture2D(uTex, vUv);",
                """vec2 q = (vUv - uRect.xy) / (uRect.zw - uRect.xy);
  if (q.x < 0.0 || q.x > 1.0 || q.y < 0.0 || q.y > 1.0) {
    gl_FragColor = vec4(0.0, 0.0, 0.0, 1.0);
    return;
  }
  vec4 lin = texture2D(uTex, (uMat * vec4(q, 0.0, 1.0)).xy);""",
            )
            .replace(
                "gl_FragColor = vec4(toLight(c.r), toLight(c.g), toLight(c.b), lin.a);",
                "gl_FragColor = vec4(matchColors(c), 1.0);",
            )

        /** The same for HDR pictures, in GLSL ES 3: the raw YUV numbers
         * (GL_EXT_YUV_target) turned into colours with [BT2020_LIMITED] or
         * [BT2020_FULL]. */
        val LAYER_FRAGMENT_YUV: String = LAYER_FRAGMENT
            .replace(
                "#version 100\n#extension GL_OES_EGL_image_external : require\n",
                "#version 300 es\n#extension GL_EXT_YUV_target : require\n",
            )
            .replace(
                "uniform samplerExternalOES uTex;",
                "uniform __samplerExternal2DY2YEXT uTex;\nuniform mat3 uYuvToRgb;\nuniform vec3 uYuvOffset;",
            )
            .replace("varying vec2 vUv;", "in vec2 vUv;\nout vec4 fragColor;")
            .replace(
                "vec4 lin = texture2D(uTex, (uMat * vec4(q, 0.0, 1.0)).xy);",
                "vec4 lin = vec4(clamp(uYuvToRgb * (texture(uTex, (uMat * vec4(q, 0.0, 1.0)).xy).rgb - uYuvOffset), 0.0, 1.0), 1.0);",
            )
            .replace("texture2D(", "texture(")
            .replace("gl_FragColor", "fragColor")
    }
}
