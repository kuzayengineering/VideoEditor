package com.kuzayengineering.video_editor

import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.os.Build
import android.provider.MediaStore
import android.util.Size
import java.io.ByteArrayOutputStream

/**
 * The phone's videos by folder, for the app's own video browser (names,
 * lengths, sizes and thumbnails, which Android's pickers don't all show).
 * Read from the phone's media list; nothing leaves the phone.
 */
object VideoLibrary {
    private val collection = MediaStore.Video.Media.EXTERNAL_CONTENT_URI

    /** Folders with videos: id, name, place, count, newest video's id. */
    fun folders(context: Context): List<Map<String, Any?>> {
        val out = LinkedHashMap<String, MutableMap<String, Any?>>()
        val cols = mutableListOf(
            MediaStore.Video.Media._ID,
            MediaStore.Video.Media.BUCKET_ID,
            MediaStore.Video.Media.BUCKET_DISPLAY_NAME,
        )
        if (Build.VERSION.SDK_INT >= 29) cols += MediaStore.Video.Media.RELATIVE_PATH
        context.contentResolver.query(
            collection, cols.toTypedArray(), null, null,
            "${MediaStore.Video.Media.DATE_MODIFIED} DESC",
        )?.use { c ->
            val id = c.getColumnIndexOrThrow(MediaStore.Video.Media._ID)
            val bucket = c.getColumnIndexOrThrow(MediaStore.Video.Media.BUCKET_ID)
            val name = c.getColumnIndexOrThrow(MediaStore.Video.Media.BUCKET_DISPLAY_NAME)
            val path = if (Build.VERSION.SDK_INT >= 29) c.getColumnIndex(MediaStore.Video.Media.RELATIVE_PATH) else -1
            while (c.moveToNext()) {
                val b = c.getString(bucket) ?: "?"
                val f = out.getOrPut(b) {
                    mutableMapOf(
                        "id" to b,
                        "name" to (c.getString(name) ?: "Videos"),
                        "path" to (if (path >= 0) c.getString(path) else null),
                        "count" to 0,
                        "cover" to uriOf(c.getLong(id)),
                    )
                }
                f["count"] = (f["count"] as Int) + 1
            }
        }
        return out.values.sortedBy { (it["name"] as String).lowercase() }
    }

    /** The videos in folder [bucketId], newest first. */
    fun videosIn(context: Context, bucketId: String): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        val cols = arrayOf(
            MediaStore.Video.Media._ID,
            MediaStore.Video.Media.DISPLAY_NAME,
            MediaStore.Video.Media.DURATION,
            MediaStore.Video.Media.SIZE,
            MediaStore.Video.Media.DATE_TAKEN,
            MediaStore.Video.Media.DATE_MODIFIED,
        )
        context.contentResolver.query(
            collection, cols, "${MediaStore.Video.Media.BUCKET_ID} = ?", arrayOf(bucketId),
            "${MediaStore.Video.Media.DATE_MODIFIED} DESC",
        )?.use { c ->
            while (c.moveToNext()) {
                val taken = c.getLong(4).takeIf { it > 0 } ?: (c.getLong(5) * 1000)
                out += mapOf(
                    "uri" to uriOf(c.getLong(0)),
                    "name" to (c.getString(1) ?: "video"),
                    "durationMs" to c.getLong(2),
                    "size" to c.getLong(3),
                    "dateMs" to taken,
                )
            }
        }
        return out
    }

    private fun uriOf(id: Long) = ContentUris.withAppendedId(collection, id).toString()

    /** A small picture of the video (JPEG), or null. */
    fun thumbnail(context: Context, uri: String, size: Int): ByteArray? {
        val u = android.net.Uri.parse(uri)
        val bmp: Bitmap = try {
            if (Build.VERSION.SDK_INT >= 29) {
                context.contentResolver.loadThumbnail(u, Size(size, size), null)
            } else {
                @Suppress("DEPRECATION")
                MediaStore.Video.Thumbnails.getThumbnail(
                    context.contentResolver, ContentUris.parseId(u),
                    MediaStore.Video.Thumbnails.MINI_KIND, null,
                ) ?: return null
            }
        } catch (_: Exception) {
            return null
        }
        val out = ByteArrayOutputStream()
        bmp.compress(Bitmap.CompressFormat.JPEG, 80, out)
        bmp.recycle()
        return out.toByteArray()
    }
}
