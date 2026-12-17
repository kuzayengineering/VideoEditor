package com.kuzayengineering.video_editor

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream

/**
 * Secure projects on the phone: encrypting picked videos and sounds into
 * the vault, decrypting them for editing, saving a normal copy back to the
 * phone, and finding the phone's own copy of a picked file (to delete it).
 * The encryption itself is in [Vault].
 */
object VaultFiles {
    /** Opens a picked file (content:// address) or a file path. The
     * original in the media library is preferred, as the photo picker's
     * copy has the place it was filmed removed. */
    private fun open(context: Context, source: String): Pair<InputStream, Long> {
        if (!source.startsWith("content:")) {
            val f = File(source)
            return FileInputStream(f) to f.length()
        }
        val uri = Uri.parse(source)
        val size = try {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)
                ?.use { c -> if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else -1L } ?: -1L
        } catch (_: Exception) {
            -1L
        }
        val original = libraryItem(source)
        if (original != null) {
            try {
                val o = if (Build.VERSION.SDK_INT >= 29) MediaStore.setRequireOriginal(original) else original
                context.contentResolver.openInputStream(o)?.let { return it to size }
            } catch (_: Exception) {
                // No access to the original: the picked copy is used.
            }
        }
        val input = context.contentResolver.openInputStream(uri)
            ?: throw IllegalStateException("Couldn't open the file")
        return input to size
    }

    /** Encrypts [source] into [output] (written to a side file, then
     * renamed, so a half-made file is never left under that name). */
    fun encrypt(context: Context, key: ByteArray, source: String, output: String): Long {
        val (input, size) = open(context, source)
        val out = File(output)
        out.parentFile?.mkdirs()
        val part = File("$output.part")
        input.use { i ->
            BufferedOutputStream(FileOutputStream(part), 1 shl 16).use { o ->
                Vault.encrypt(key, BufferedInputStream(i, 1 shl 16), o, size)
            }
        }
        if (!part.renameTo(out)) {
            part.delete()
            throw IllegalStateException("Couldn't save the encrypted file")
        }
        return out.length()
    }

    /** Decrypts the vault file [input] to [output] (side file, then renamed). */
    fun decrypt(key: ByteArray, input: String, output: String) {
        val src = File(input)
        val out = File(output)
        out.parentFile?.mkdirs()
        val part = File("$output.part")
        try {
            BufferedInputStream(FileInputStream(src), 1 shl 16).use { i ->
                BufferedOutputStream(FileOutputStream(part), 1 shl 16).use { o ->
                    Vault.decrypt(key, i, o, src.length())
                }
            }
        } catch (e: Exception) {
            part.delete()
            throw e
        }
        if (!part.renameTo(out)) {
            part.delete()
            throw IllegalStateException("Couldn't write the file")
        }
    }

    /** Saves a normal (not encrypted) copy to the phone: videos to
     * Movies/Video Editor, sounds to Music/Video Editor. Returns where. */
    fun saveToPhone(context: Context, key: ByteArray, input: String, fileName: String, audio: Boolean): String {
        val relative = (if (audio) Environment.DIRECTORY_MUSIC else Environment.DIRECTORY_MOVIES) + "/Video Editor"
        val collection = if (audio) {
            MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        } else {
            MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        }
        val ext = fileName.substringAfterLast('.', "").lowercase()
        val mime = when {
            audio && ext == "mp3" -> "audio/mpeg"
            audio && (ext == "m4a" || ext == "aac") -> "audio/mp4"
            audio && ext == "wav" -> "audio/wav"
            audio && ext == "ogg" -> "audio/ogg"
            audio && ext == "flac" -> "audio/flac"
            audio -> "audio/*"
            ext == "mov" -> "video/quicktime"
            ext == "webm" -> "video/webm"
            ext == "mkv" -> "video/x-matroska"
            else -> "video/mp4"
        }
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relative)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val resolver = context.contentResolver
        val item = resolver.insert(collection, values)
            ?: throw IllegalStateException("Couldn't create the file")
        try {
            val src = File(input)
            BufferedInputStream(FileInputStream(src), 1 shl 16).use { i ->
                val o = resolver.openOutputStream(item) ?: throw IllegalStateException("Couldn't write the file")
                BufferedOutputStream(o, 1 shl 16).use { Vault.decrypt(key, i, it, src.length()) }
            }
            resolver.update(item, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            try {
                resolver.delete(item, null, null)
            } catch (_: Exception) {
            }
            throw e
        }
        return "$relative/$fileName"
    }

    /**
     * The phone's media-library entry for a picked file, which can be
     * deleted (after the user agrees): from the photo picker, the video
     * browser, or the file picker's Videos/Audio sections. Null for other
     * places (e.g. Downloads), which the app can't delete.
     */
    fun libraryItem(source: String): Uri? {
        if (!source.startsWith("content:")) return null
        val uri = Uri.parse(source)
        try {
            when (uri.authority) {
                MediaStore.AUTHORITY -> {
                    val id = uri.lastPathSegment?.toLongOrNull() ?: return null
                    val path = uri.path ?: return null
                    return when {
                        path.contains("/picker") ->
                            ContentUris.withAppendedId(MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL), id)
                        path.contains("/video/") || path.contains("/audio/") || path.contains("/images/") -> uri
                        else -> null
                    }
                }
                "com.android.providers.media.documents" -> {
                    val doc = DocumentsContract.getDocumentId(uri)
                    val type = doc.substringBefore(':')
                    val id = doc.substringAfter(':').toLongOrNull() ?: return null
                    val collection = when (type) {
                        "video" -> MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
                        "audio" -> MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
                        else -> return null
                    }
                    return ContentUris.withAppendedId(collection, id)
                }
            }
        } catch (_: Exception) {
        }
        return null
    }
}
