package com.kuzayengineering.video_editor

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.DocumentsContract
import android.provider.MediaStore
import androidx.media3.common.MimeTypes
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import java.io.File
import java.util.concurrent.Executors

/** Everything the export needs, sent from the Flutter side. */
data class ExportRequest(
    val segments: List<Segment>,
    val audioTracks: List<List<Segment>>,
    val texts: List<TextLayer>,
    val dips: List<Dip>,
    /** The custom zooms, in timeline time. */
    val zooms: List<ZoomSpan> = emptyList(),
    /** With the project's sound leveling: the finished mix's peak limit. */
    val limitDb: Double? = null,
    val blends: BlendInput?,
    val pips: List<PipLayer>,
    /** If blending the transitions fails: the same video with every
     * transition as a dip through black (what older versions did). */
    val fallbackSegments: List<Segment>?,
    val fallbackDips: List<Dip>?,
    val width: Int,
    val height: Int,
    val frameRate: Double,
    val bitrate: Int,
    val codec: String, // "hevc" or "h264"
    val range: String, // "hlg", "hdr10" or "sdr"
    val folder: String?, // tree URI, or null for Movies/Video Editor
    val fileName: String,
    val expectedFrames: Long,
    val expectedDurationUs: Long,
    /** The recording date to give the video (ms since 1970), if chosen. */
    val createdAtMs: Long?,
    /** Write no date taken at all (the headers' dates set to "unknown"). */
    val noDate: Boolean = false,
    /** Where the first clip was filmed (ISO 6709), written into the file. */
    val location: String? = null,
    /** Chapters: start (µs) and title. */
    val chapters: List<Pair<Long, String>> = emptyList(),
    /** False on the automatic second try after a stall: no frame dropping
     * at all (see CompositionFactory). */
    val frameCap: Boolean = true,
    /** The sound effects have been made into files (see SoundPrep). */
    val soundPrepared: Boolean = false,
) {
    companion object {
        fun from(m: Map<String, Any?>) = ExportRequest(
            segments = @Suppress("UNCHECKED_CAST") Segment.listFrom(m["segments"] as List<Map<String, Any?>>),
            audioTracks = @Suppress("UNCHECKED_CAST") (m["audioTracks"] as List<List<Map<String, Any?>>>?)
                ?.map { Segment.listFrom(it) } ?: emptyList(),
            texts = @Suppress("UNCHECKED_CAST") (m["texts"] as List<Map<String, Any?>>?)
                ?.map { TextLayer.from(it) } ?: emptyList(),
            dips = (m["dips"] as List<*>?)?.map { Dip.from(it as Map<*, *>) } ?: emptyList(),
            zooms = (m["zooms"] as List<*>?)?.map { ZoomSpan.from(it as Map<*, *>) } ?: emptyList(),
            limitDb = (m["limitDb"] as Number?)?.toDouble(),
            blends = BlendInput.from(m),
            pips = PipLayer.listFrom(m),
            fallbackSegments = @Suppress("UNCHECKED_CAST") (m["fallbackSegments"] as List<Map<String, Any?>>?)
                ?.let { Segment.listFrom(it) },
            fallbackDips = (m["fallbackDips"] as List<*>?)?.map { Dip.from(it as Map<*, *>) },
            width = (m["width"] as Number).toInt(),
            height = (m["height"] as Number).toInt(),
            frameRate = (m["frameRate"] as Number).toDouble(),
            bitrate = (m["bitrate"] as Number).toInt(),
            codec = m["codec"] as String,
            range = m["range"] as String,
            folder = m["folder"] as String?,
            fileName = m["fileName"] as String,
            expectedFrames = (m["expectedFrames"] as Number).toLong(),
            expectedDurationUs = (m["expectedDurationUs"] as Number).toLong(),
            createdAtMs = (m["createdAtMs"] as Number?)?.toLong(),
            noDate = m["noDate"] as Boolean? ?: false,
            location = m["location"] as String?,
            chapters = (m["chapters"] as List<*>?)?.mapNotNull { c ->
                val e = c as? Map<*, *> ?: return@mapNotNull null
                ((e["startUs"] as Number).toLong()) to (e["title"] as String? ?: "")
            } ?: emptyList(),
        )
    }
}

/**
 * Runs exports. Lives for the whole app process, so an export keeps going and
 * can be checked on even if the editor screen is closed.
 *
 * Media3's Transformer processes frames one by one from their timestamps and
 * waits for the encoder, never for a clock, so a slow or busy phone makes the
 * export take longer but cannot drop or freeze frames.
 */
object ExportManager {
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()

    @Volatile private var state = "idle"
    @Volatile private var fraction = 0.0
    @Volatile private var message: String? = null
    @Volatile private var location: String? = null
    @Volatile private var verification: Map<String, Any?>? = null

    private var transformer: Transformer? = null
    private var request: ExportRequest? = null
    private var tempFile: File? = null
    private var service: ExportService? = null
    internal var pending: ExportRequest? = null

    fun status(): Map<String, Any?> = mapOf(
        "state" to state,
        "fraction" to fraction,
        "message" to message,
        "location" to location,
        "verification" to verification,
    )

    val isBusy: Boolean get() = state == "preparing" || state == "running" || state == "finishing"

    fun start(context: Context, req: ExportRequest) {
        if (isBusy) throw IllegalStateException("An export is already running.")
        state = "preparing"
        fraction = 0.0
        message = null
        location = null
        verification = null
        fallbackNote = ""
        pending = req
        val intent = Intent(context, ExportService::class.java)
        if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent) else context.startService(intent)
    }

    /** Called by the service once it is in the foreground. */
    internal fun run(svc: ExportService, req: ExportRequest) {
        service = svc
        request = req
        val ctx = svc.applicationContext
        if (!req.soundPrepared && SoundPrep.needed(req.audioTracks)) {
            // Sound effects are made first, into plain sound files (see
            // SoundPrep), then the export starts with those.
            message = "Preparing sound effects…"
            io.execute {
                val tracks = try {
                    SoundPrep.prepare(ctx, req.audioTracks) { service !== svc || !isBusy }
                } catch (e: Exception) {
                    req.audioTracks
                }
                main.post {
                    if (service === svc && state == "preparing") {
                        run(svc, req.copy(audioTracks = tracks, soundPrepared = true))
                    }
                }
            }
            return
        }
        val temp = File(ctx.cacheDir, "export-in-progress.mp4").apply { delete() }
        tempFile = temp

        try {
            val maxSourceFps = req.segments.maxOf { it.frameRate }
            // HDR inputs stay HDR (Media3 keeps the clips' own HDR format), or
            // are tone-mapped on the graphics chip when SDR is chosen.
            val hdrMode = if (req.range == "sdr") {
                Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL
            } else {
                Composition.HDR_MODE_KEEP_HDR
            }
            val composition = CompositionFactory.build(
                req.segments, req.width, req.height,
                if (req.frameCap) Math.round(req.frameRate).toInt() else null, hdrMode,
                audioTracks = req.audioTracks,
                withGain = true,
                texts = req.texts,
                dips = req.dips,
                zooms = req.zooms,
                limitDb = req.limitDb,
                blends = req.blends,
                pips = req.pips,
            )

            val encoders = DefaultEncoderFactory.Builder(ctx)
                .setRequestedVideoEncoderSettings(
                    VideoEncoderSettings.Builder()
                        .setBitrate(req.bitrate)
                        .setBitrateMode(MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR)
                        .build()
                )
                .setEnableFallback(true)
                .build()

            // Media3 is driven from a thread of its own (not the app's main
            // thread): its progress question waits for an answer, so if the
            // export ever got stuck the whole app would freeze with it.
            val thread = android.os.HandlerThread(
                "export", android.os.Process.THREAD_PRIORITY_BACKGROUND,
            ).apply { start() }
            exportThread?.let(Throttle::retireLater)
            exportThread = thread
            val work = Handler(thread.looper)
            this.work = work
            ExportTrace.reset(req.expectedDurationUs)
            writtenSince = 0L
            wrapping = false
            val t = Transformer.Builder(ctx)
                .setLooper(thread.looper)
                .setVideoMimeType(if (req.codec == "h264") MimeTypes.VIDEO_H264 else MimeTypes.VIDEO_H265)
                .setAudioMimeType(MimeTypes.AUDIO_AAC)
                .setEncoderFactory(encoders)
                .setMuxerFactory(ExportTrace.MuxerFactory())
                .addListener(object : Transformer.Listener {
                    override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                        main.post { if (transformer != null && transformer === tRef) onEncoded() }
                    }

                    override fun onError(
                        composition: Composition,
                        exportResult: ExportResult,
                        exportException: ExportException,
                    ) {
                        main.post { if (transformer != null && transformer === tRef) failedWith(exportException) }
                    }

                    fun failedWith(exportException: ExportException) {
                        val fallback = req.fallbackSegments
                        if ((req.blends != null || req.pips.isNotEmpty()) && fallback != null) {
                            // Mixing the clips didn't work on this phone: try
                            // again with simple dips through black.
                            transformer = null
                            fallbackNote = "\n\nTransitions are shown as fades " +
                                "through black and picture in picture is left out, " +
                                "because layering the clips failed:\n" +
                                TransitionRenderer.describe(exportException)
                            main.post {
                                run(svc, req.copy(
                                    segments = fallback,
                                    dips = req.fallbackDips ?: emptyList(),
                                    blends = null,
                                    pips = emptyList(),
                                    fallbackSegments = null,
                                ))
                            }
                            return
                        }
                        fail(
                            "Export failed:\n" + TransitionRenderer.describe(exportException) +
                                if (fallbackNote.isNotEmpty()) {
                                    "\n\n(This was the second try.)$fallbackNote"
                                } else {
                                    ""
                                }
                        )
                    }
                })
                .build()
            tRef = t
            transformer = t
            state = "running"
            message = if (maxSourceFps + 0.5 < req.frameRate) {
                "Encoding (your clips are ${"%.0f".format(maxSourceFps)} fps, so that rate is kept)"
            } else "Encoding"
            lastProgress = -1
            lastProgressAt = android.os.SystemClock.elapsedRealtime()
            work.post {
                try {
                    t.start(composition, temp.absolutePath)
                } catch (e: Exception) {
                    main.post { fail("Export could not start: ${e.message ?: e}") }
                    return@post
                }
                pollProgress(t)
            }
            main.postDelayed(::watchdog, 2000)
        } catch (e: Exception) {
            fail("Export could not start: ${e.message ?: e}")
        }
    }

    private val holder = ProgressHolder()
    private var exportThread: android.os.HandlerThread? = null
    @Volatile private var work: Handler? = null
    /** The current export's Transformer, for its callbacks to check against. */
    @Volatile private var tRef: Transformer? = null

    /** Added to the result when the transitions had to be simplified. */
    private var fallbackNote = ""

    // Stall watchdog: when the progress hasn't moved for a while, the export
    // is stopped with a description of what it was making, rather than
    // sitting at the same percentage for ever.
    @Volatile private var lastProgress = -1
    @Volatile private var lastProgressAt = 0L
    private val stallMs = 90_000L

    /** On the export's own thread: asks Media3 how far it is. */
    private fun pollProgress(t: Transformer) {
        if (tRef !== t || state != "running") return
        if (t.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) {
            val p = holder.progress
            fraction = (p / 100.0).coerceIn(0.0, 0.97)
            if (p != lastProgress) {
                lastProgress = p
                lastProgressAt = android.os.SystemClock.elapsedRealtime()
                main.post { service?.updateNotification((fraction * 100).toInt(), "Exporting video") }
            }
        }
        work?.postDelayed({ pollProgress(t) }, 500)
    }

    /**
     * On the main thread: when the progress hasn't moved for a while (or
     * Media3 stopped answering), the export is stopped with a description
     * of what it was making, instead of sitting there for ever.
     */
    private fun watchdog() {
        val t = transformer ?: return
        if (state != "running") return
        // Everything is written but Media3 hasn't wrapped up (a sound clip
        // that runs on has kept it going before): after ten seconds, the
        // file is closed off as it is and saved.
        if (ExportTrace.everythingWritten()) {
            val now = android.os.SystemClock.elapsedRealtime()
            if (writtenSince == 0L) writtenSince = now
            if (now - writtenSince > 10_000L) {
                wrapUp(t)
                return
            }
        } else {
            writtenSince = 0L
        }
        if (android.os.SystemClock.elapsedRealtime() - lastProgressAt > stallMs) {
            val details = describe()
            val at = lastProgress
            // Stop it on its own thread (it may never answer); forget it here.
            work?.post { try { t.cancel() } catch (_: Exception) {} }
            exportThread?.let(Throttle::retireLater)
            exportThread = null
            val req = request
            val svc = service
            if (req != null && svc != null && req.frameCap) {
                // Second try, with no frame dropping at all.
                transformer = null
                tRef = null
                fallbackNote += "\n\n(The first try stalled at $at%; this was the second try.)"
                message = "Trying again (the first try got stuck at $at%)…"
                run(svc, req.copy(frameCap = false))
                return
            }
            fail(
                "The export stopped making progress at $at% and was stopped. " +
                    "Please copy these details and send them:\n$details"
            )
            return
        }
        main.postDelayed(::watchdog, 2000)
    }

    /** When [ExportTrace.everythingWritten] first held (0: not yet). */
    private var writtenSince = 0L
    /** Between [wrapUp] stopping Media3 and the file being saved. */
    @Volatile private var wrapping = false

    /**
     * Stops Media3 (which closes the file off with everything written so
     * far) and saves the video as usual. If Media3 doesn't answer, it's
     * reported as a stuck export after all.
     */
    private fun wrapUp(t: Transformer) {
        val details = describe()
        state = "finishing"
        wrapping = true
        tRef = null
        message = "Finishing the video…"
        var answered = false
        work?.post {
            try { t.cancel() } catch (_: Exception) {}
            main.post {
                if (!wrapping || state != "finishing") return@post
                wrapping = false
                answered = true
                onEncoded()
            }
        }
        exportThread?.let(Throttle::retireLater)
        exportThread = null
        main.postDelayed({
            if (!answered && wrapping && state == "finishing") {
                wrapping = false
                transformer = null
                fail(
                    "The export got stuck at the very end and couldn't be finished. " +
                        "Please copy these details and send them:\n$details"
                )
            }
        }, 20_000L)
    }

    /** What the export was made of (for reports of stuck exports). */
    private fun describe(): String {
        val r = request ?: return "(no details)"
        fun ms(us: Long) = "${us / 1000}ms"
        fun seg(x: Segment) = buildString {
            append(x.source.substringAfterLast('/').take(24))
            append(" ").append(ms(x.inUs)).append("–").append(ms(x.outUs))
            if (Math.abs(x.speed - 1.0) > 0.001) append(" ×").append(x.speed)
            if (x.hasEffects) append(" fx")
            if (x.fx != null) append(" sound-fx")
            if (x.fadeInUs > 0 || x.fadeOutUs > 0) append(" fade")
            if (x.startUs > 0) append(" @").append(ms(x.startUs))
            if (!x.hasAudio) append(" no-sound")
        }
        val version = try {
            val c = service?.applicationContext
            c?.packageManager?.getPackageInfo(c.packageName, 0)?.versionName ?: "?"
        } catch (_: Exception) {
            "?"
        }
        return buildString {
            append("app $version; ")
            append("size ${r.width}x${r.height} ${r.frameRate}fps ${r.codec} ${r.range}; ")
            append("expected ${ms(r.expectedDurationUs)}, ${r.expectedFrames} frames\n")
            append("video: ").append(r.segments.joinToString("; ") { seg(it) }).append("\n")
            r.audioTracks.forEachIndexed { i, t ->
                append("sound ${i + 1}: ").append(t.joinToString("; ") { seg(it) }).append("\n")
            }
            if (!r.frameCap) append("(second try, no frame dropping)\n")
            append("texts ${r.texts.size}, dips ${r.dips.size}, pip ${r.pips.size}, ")
            append("blends ${if (r.blends != null) "yes" else "no"}\n")
            append(ExportTrace.report())
        }
    }

    private fun onEncoded() {
        transformer = null
        state = "finishing"
        fraction = 0.98
        message = "Checking and saving the video…"
        service?.updateNotification(98, "Saving video")
        val req = request ?: return
        val temp = tempFile ?: return
        val ctx = service?.applicationContext ?: return
        io.execute {
            try {
                if (req.noDate) Mp4Dates.clear(temp)
                else req.createdAtMs?.let { Mp4Dates.set(temp, it) }
                req.location?.let {
                    // The video is fine without it, so a problem here is
                    // not a failed export.
                    try {
                        Mp4Location.set(temp, it)
                    } catch (_: Exception) {
                    }
                }
                if (req.chapters.isNotEmpty()) {
                    try {
                        Mp4Location.setChapters(temp, req.chapters)
                    } catch (_: Exception) {
                    }
                }
                verification = verify(temp, req)
                location = saveToDestination(ctx, temp, req)
                temp.delete()
                main.post { finish("done", "Saved to $location$fallbackNote") }
            } catch (e: Exception) {
                main.post { fail("Could not save the video: ${e.message ?: e}") }
            }
        }
    }

    private fun verify(file: File, req: ExportRequest): Map<String, Any?> {
        val ex = MediaExtractor()
        try {
            ex.setDataSource(file.absolutePath)
            var track = -1
            var durationUs = 0L
            var isHdr: Boolean? = null
            for (i in 0 until ex.trackCount) {
                val f = ex.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true) {
                    track = i
                    if (f.containsKey(MediaFormat.KEY_DURATION)) durationUs = f.getLong(MediaFormat.KEY_DURATION)
                    if (f.containsKey(MediaFormat.KEY_COLOR_TRANSFER)) {
                        val tr = f.getInteger(MediaFormat.KEY_COLOR_TRANSFER)
                        isHdr = tr == 6 || tr == 7
                    }
                }
            }
            var frames = 0L
            if (track >= 0) {
                ex.selectTrack(track)
                while (ex.sampleTime >= 0) {
                    frames++
                    ex.advance()
                }
            }
            return mapOf(
                "expectedFrames" to req.expectedFrames,
                "actualFrames" to frames,
                "expectedDurationUs" to req.expectedDurationUs,
                "actualDurationUs" to durationUs,
                "isHdr" to isHdr,
            )
        } finally {
            ex.release()
        }
    }

    private fun saveToDestination(ctx: Context, file: File, req: ExportRequest): String {
        val resolver = ctx.contentResolver
        val folder = req.folder
        if (folder != null) {
            val tree = Uri.parse(folder)
            val parentId = DocumentsContract.getTreeDocumentId(tree)
            val parent = DocumentsContract.buildDocumentUriUsingTree(tree, parentId)
            // Never overwrite: a number on the end if the name is taken.
            val taken = mutableSetOf<String>()
            resolver.query(
                DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentId),
                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null,
            )?.use { c -> while (c.moveToNext()) c.getString(0)?.let { taken += it } }
            val fileName = freeName(req.fileName) { it in taken }
            val target = DocumentsContract.createDocument(resolver, parent, "video/mp4", fileName)
                ?: throw IllegalStateException("The chosen folder can't be written to.")
            resolver.openOutputStream(target)!!.use { out -> file.inputStream().use { it.copyTo(out, 1 shl 20) } }
            val name = Uri.decode(parentId).substringAfter(':')
            return "$name/$fileName"
        }
        val relative = "${Environment.DIRECTORY_MOVIES}/Video Editor"
        val collection = MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        // Never overwrite: a number on the end if the name is taken.
        val fileName = freeName(req.fileName) { candidate ->
            resolver.query(
                collection,
                arrayOf(MediaStore.Video.Media._ID),
                "${MediaStore.Video.Media.RELATIVE_PATH} LIKE ? AND ${MediaStore.Video.Media.DISPLAY_NAME} = ?",
                arrayOf("$relative%", candidate),
                null,
            )?.use { it.count > 0 } ?: false
        }
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, fileName)
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            put(MediaStore.Video.Media.RELATIVE_PATH, relative)
            put(MediaStore.Video.Media.IS_PENDING, 1)
            req.createdAtMs?.let { put(MediaStore.Video.Media.DATE_TAKEN, it) }
        }
        val uri = resolver.insert(collection, values)
            ?: throw IllegalStateException("Couldn't create the file in Movies.")
        try {
            resolver.openOutputStream(uri)!!.use { out -> file.inputStream().use { it.copyTo(out, 1 shl 20) } }
            values.clear()
            values.put(MediaStore.Video.Media.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
        return "$relative/$fileName"
    }

    /** [name], or "name_2.mp4", "name_3.mp4"… : the first not [taken]. */
    private fun freeName(name: String, taken: (String) -> Boolean): String {
        if (!taken(name)) return name
        val dot = name.lastIndexOf('.')
        val stem = if (dot > 0) name.substring(0, dot) else name
        val ext = if (dot > 0) name.substring(dot) else ""
        var n = 2
        while (taken("${stem}_$n$ext")) n++
        return "${stem}_$n$ext"
    }

    fun cancel() {
        main.post {
            if (!isBusy) return@post
            val t = transformer
            work?.post { try { t?.cancel() } catch (_: Exception) {} }
            transformer = null
            tempFile?.delete()
            finish("cancelled", "Export cancelled.")
        }
    }

    internal fun fail(text: String) {
        transformer = null
        tRef = null
        tempFile?.delete()
        finish("failed", text)
    }

    private fun finish(newState: String, text: String) {
        state = newState
        message = text
        if (newState == "done") fraction = 1.0
        service?.finish(newState == "done", text)
        service = null
    }
}

/**
 * A foreground service: Android's official way to say "important work in
 * progress". It shows a progress notification and keeps the export running
 * when the app is in the background or the screen is off.
 */
class ExportService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        CompositionFactory.context = applicationContext
        val req = ExportManager.pending
        ExportManager.pending = null
        startInForeground()
        if (req == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        wakeLock = (getSystemService(POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "VideoEditor:export")
            .apply { acquire(6 * 60 * 60 * 1000L) }
        ExportManager.run(this, req)
        return START_NOT_STICKY
    }

    private fun channel(): String {
        val id = "export"
        if (Build.VERSION.SDK_INT >= 26) {
            val nm = getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(id) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(id, "Video export", NotificationManager.IMPORTANCE_LOW))
            }
        }
        return id
    }

    private fun builder(): Notification.Builder {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return (if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channel())
        else @Suppress("DEPRECATION") Notification.Builder(this))
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentIntent(open)
            .setOnlyAlertOnce(true)
    }

    private fun startInForeground() {
        val n = builder().setContentTitle("Exporting video").setProgress(100, 0, true).setOngoing(true).build()
        if (Build.VERSION.SDK_INT >= 35) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING)
        } else if (Build.VERSION.SDK_INT >= 29) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
    }

    fun updateNotification(percent: Int, title: String) {
        val n = builder().setContentTitle(title).setContentText("$percent%")
            .setProgress(100, percent, false).setOngoing(true).build()
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, n)
    }

    fun finish(success: Boolean, text: String) {
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        if (Build.VERSION.SDK_INT >= 24) stopForeground(STOP_FOREGROUND_DETACH)
        val n = builder()
            .setSmallIcon(if (success) android.R.drawable.stat_sys_upload_done else android.R.drawable.stat_notify_error)
            .setContentTitle(if (success) "Export complete" else "Export stopped")
            .setContentText(text)
            .setAutoCancel(true)
            .build()
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, n)
        stopSelf()
    }

    /** Android 15+: called if the daily time limit for this kind of work runs out. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        ExportManager.fail("Android stopped the export because it ran too long.")
    }

    override fun onDestroy() {
        wakeLock?.let { if (it.isHeld) it.release() }
        super.onDestroy()
    }

    companion object {
        private const val NOTIFICATION_ID = 7
    }
}
