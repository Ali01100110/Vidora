package com.savevideos.save_videos

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Saving finished files where the user can find them, plus the shared library list. */
object MediaSaver {
    /** The app's folder inside Movies/, Music/ and Pictures/. */
    const val ALBUM = "Vidora"

    /** Folder name used before the app was renamed: still scanned by "Find existing". */
    private const val OLD_ALBUM = "Save Videos"


    fun mimeFor(ext: String): String = when (ext.lowercase()) {
        "mp4", "m4v" -> "video/mp4"
        "mov" -> "video/quicktime"
        "webm" -> "video/webm"
        "mkv" -> "video/x-matroska"
        "3gp" -> "video/3gpp"
        "mp3" -> "audio/mpeg"
        "m4a", "aac" -> "audio/mp4"
        "opus", "ogg" -> "audio/ogg"
        "wav" -> "audio/wav"
        "jpg", "jpeg" -> "image/jpeg"
        "png" -> "image/png"
        "webp" -> "image/webp"
        "gif" -> "image/gif"
        else -> "application/octet-stream"
    }

    /** "Title [abc123].mp4" → "Title.mp4" */
    fun displayName(file: File): String =
        file.name.replace(Regex(" \\[[^\\]]+\\](?=\\.\\w+$)"), "")

    fun titledName(title: String, file: File): String {
        val clean = title.replace(Regex("[\\\\/:*?\"<>|\\n\\r\\t]"), " ").trim().take(80)
        return "${clean.ifEmpty { "Vidora" }}.${file.extension}"
    }

    /**
     * Saves [file] and returns a content:// URI the app can open later.
     * With [treeUri] the file goes into that user-picked folder; otherwise into
     * the shared Movies/ or Music/ app folder. The source is deleted.
     */
    fun save(ctx: Context, file: File, name: String, mime: String, audio: Boolean, treeUri: String?): String {
        val resolver = ctx.contentResolver
        try {
            if (treeUri != null) {
                val tree = Uri.parse(treeUri)
                val parent = DocumentsContract.buildDocumentUriUsingTree(
                    tree, DocumentsContract.getTreeDocumentId(tree)
                )
                val doc = DocumentsContract.createDocument(resolver, parent, mime, name)
                    ?: throw IllegalStateException("Could not write to the chosen folder. Pick it again in Settings.")
                resolver.openOutputStream(doc)!!.use { out -> file.inputStream().use { it.copyTo(out) } }
                return doc.toString()
            }

            val image = mime.startsWith("image/")
            val folder = when {
                image -> Environment.DIRECTORY_PICTURES
                audio -> Environment.DIRECTORY_MUSIC
                else -> Environment.DIRECTORY_MOVIES
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val volume = MediaStore.VOLUME_EXTERNAL_PRIMARY
                val collection = when {
                    image -> MediaStore.Images.Media.getContentUri(volume)
                    audio -> MediaStore.Audio.Media.getContentUri(volume)
                    else -> MediaStore.Video.Media.getContentUri(volume)
                }
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                    put(MediaStore.MediaColumns.MIME_TYPE, mime)
                    put(MediaStore.MediaColumns.RELATIVE_PATH, "$folder/$ALBUM")
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
                val uri = resolver.insert(collection, values)
                    ?: throw IllegalStateException("Could not create the file in $folder.")
                try {
                    resolver.openOutputStream(uri)!!.use { out -> file.inputStream().use { it.copyTo(out) } }
                    values.clear()
                    values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                    resolver.update(uri, values, null, null)
                } catch (e: Exception) {
                    resolver.delete(uri, null, null)
                    throw e
                }
                return uri.toString()
            } else {
                // Android 9 and older: write to the public folder, then index it.
                @Suppress("DEPRECATION")
                val dir = File(Environment.getExternalStoragePublicDirectory(folder), ALBUM)
                dir.mkdirs()
                var target = File(dir, name)
                var n = 1
                while (target.exists()) {
                    target = File(dir, "${name.substringBeforeLast('.')} ($n).${name.substringAfterLast('.')}")
                    n++
                }
                file.copyTo(target)
                val latch = CountDownLatch(1)
                var scanned: Uri? = null
                MediaScannerConnection.scanFile(ctx, arrayOf(target.absolutePath), arrayOf(mime)) { _, uri ->
                    scanned = uri
                    latch.countDown()
                }
                latch.await(10, TimeUnit.SECONDS)
                return (scanned ?: Uri.fromFile(target)).toString()
            }
        } finally {
            file.delete()
            file.parentFile?.takeIf { it.parentFile?.name == "ytdl" }?.deleteRecursively()
        }
    }

    /**
     * The same library.json the Flutter app reads (path_provider's app documents
     * folder is the "app_flutter" dir), so background downloads show up in My downloads.
     */
    @Synchronized
    fun addToLibrary(ctx: Context, item: JSONObject) {
        val file = File(ctx.getDir("flutter", Context.MODE_PRIVATE), "library.json")
        val list = try {
            if (file.exists()) JSONArray(file.readText()) else JSONArray()
        } catch (e: Exception) {
            JSONArray()
        }
        val updated = JSONArray().put(item)
        for (i in 0 until list.length()) updated.put(list.get(i))
        val tmp = File(file.parentFile, "library.json.tmp")
        tmp.writeText(updated.toString())
        if (!tmp.renameTo(file)) {
            file.writeText(updated.toString())
            tmp.delete()
        }
    }

    /**
     * Files already in the app's Movies/ and Music/ folders (new and old name) (e.g. after a
     * reinstall wiped the app's list). Needs media read permission to see files
     * the app didn't create itself.
     */
    fun scanExisting(ctx: Context): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        fun scan(collection: Uri, folder: String, audio: Boolean) = listOf(ALBUM, OLD_ALBUM).forEach { album ->
            val cols = arrayOf(
                MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.MIME_TYPE,
                MediaStore.MediaColumns.DATE_ADDED,
            )
            val (selection, args) = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
                "${MediaStore.MediaColumns.RELATIVE_PATH} LIKE ?" to arrayOf("$folder/$album/%")
            else
                @Suppress("DEPRECATION")
                "${MediaStore.MediaColumns.DATA} LIKE ?" to arrayOf("%/$folder/$album/%")
            ctx.contentResolver.query(collection, cols, selection, args, null)?.use { c ->
                while (c.moveToNext()) {
                    out.add(mapOf(
                        "uri" to ContentUris.withAppendedId(collection, c.getLong(0)).toString(),
                        "name" to c.getString(1),
                        "size" to c.getLong(2),
                        "mime" to (c.getString(3) ?: if (audio) "audio/mpeg" else "video/mp4"),
                        "added" to c.getLong(4),
                        "audio" to audio,
                    ))
                }
            }
        }
        scan(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, Environment.DIRECTORY_MOVIES, false)
        scan(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, Environment.DIRECTORY_MUSIC, true)
        scan(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, Environment.DIRECTORY_PICTURES, false)
        return out
    }
}
