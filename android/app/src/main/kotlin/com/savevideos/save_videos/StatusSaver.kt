package com.savevideos.save_videos

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import java.io.ByteArrayOutputStream
import java.io.File

/**
 * WhatsApp statuses.
 *
 * WhatsApp keeps the statuses you have viewed in a hidden ".Statuses" folder.
 * Since Android 11 apps can't read other apps' folders directly, so the user
 * grants access to that one folder once, through Android's own folder picker
 * (opened right at it). The grant is kept across restarts.
 */
object StatusSaver {
    private const val EXTERNAL = "com.android.externalstorage.documents"

    data class Source(val key: String, val pkg: String, val label: String, val folder: String)

    val SOURCES = listOf(
        Source("wa", "com.whatsapp", "WhatsApp", "WhatsApp"),
        Source("w4b", "com.whatsapp.w4b", "WhatsApp Business", "WhatsApp Business"),
    )

    fun source(key: String) = SOURCES.first { it.key == key }

    /** Where the statuses are: under Android/media on new WhatsApp versions, at the top on old ones. */
    private fun statusPath(s: Source): String =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) "Android/media/${s.pkg}/${s.folder}/Media/.Statuses"
        else "${s.folder}/Media/.Statuses"

    /** Opens Android's folder picker right at the statuses folder. */
    fun pickerIntent(s: Source): Intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
        putExtra(DocumentsContract.EXTRA_INITIAL_URI, DocumentsContract.buildDocumentUri(EXTERNAL, "primary:${statusPath(s)}"))
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
    }

    /** True when [tree] really is a WhatsApp ".Statuses" folder (not some other folder the user picked). */
    fun isStatusFolder(tree: Uri): Boolean =
        DocumentsContract.getTreeDocumentId(tree).trimEnd('/').endsWith(".Statuses")

    private fun sourceOf(tree: Uri): Source {
        val id = DocumentsContract.getTreeDocumentId(tree)
        return if (id.contains("com.whatsapp.w4b") || id.contains("WhatsApp Business")) SOURCES[1] else SOURCES[0]
    }

    private fun grantedTrees(ctx: Context): List<Uri> =
        ctx.contentResolver.persistedUriPermissions
            .filter { it.isReadPermission && isStatusFolder(it.uri) }
            .map { it.uri }

    private fun installed(ctx: Context, pkg: String): Boolean = try {
        ctx.packageManager.getPackageInfo(pkg, 0)
        true
    } catch (e: PackageManager.NameNotFoundException) {
        false
    }

    /** [{key, label, installed, granted}] */
    fun sources(ctx: Context): List<Map<String, Any>> {
        val granted = grantedTrees(ctx).map { sourceOf(it).key }.toSet()
        return SOURCES.map {
            mapOf("key" to it.key, "label" to it.label, "installed" to installed(ctx, it.pkg), "granted" to (it.key in granted))
        }
    }

    /** Every photo/video status from every folder we were given, newest first. */
    fun list(ctx: Context): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        for (tree in grantedTrees(ctx)) {
            val src = sourceOf(tree)
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
            val cols = arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_SIZE,
                DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            )
            try {
                ctx.contentResolver.query(children, cols, null, null, null)?.use { c ->
                    while (c.moveToNext()) {
                        val name = c.getString(1) ?: continue
                        val mime = c.getString(2) ?: ""
                        if (name.startsWith(".") || !(mime.startsWith("image/") || mime.startsWith("video/"))) continue
                        out.add(mapOf(
                            "uri" to DocumentsContract.buildDocumentUriUsingTree(tree, c.getString(0)).toString(),
                            "name" to name,
                            "mime" to mime,
                            "size" to c.getLong(3),
                            "modified" to c.getLong(4),
                            "source" to src.key,
                        ))
                    }
                }
            } catch (e: Exception) {
                // Folder gone (WhatsApp uninstalled / storage cleared): just show nothing for it.
            }
        }
        return out.sortedByDescending { it["modified"] as Long }
    }

    /** A JPEG preview no bigger than [maxSide] px, plus the video length in ms (0 for photos). */
    fun thumbnail(ctx: Context, uri: Uri, video: Boolean, maxSide: Int): Map<String, Any> {
        val bmp: Bitmap
        var duration = 0L
        if (video) {
            val r = MediaMetadataRetriever()
            try {
                r.setDataSource(ctx, uri)
                duration = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
                // Many clips fade in from black. Try a keyframe ~3 s in (cheap); if that is
                // still dark, decode the exact middle frame (slower, but only for those).
                val us = duration * 1000L
                var frame = r.getFrameAtTime(minOf(3_000_000L, us / 4), MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                if (frame == null || isDark(frame)) {
                    frame = r.getFrameAtTime(us / 2, MediaMetadataRetriever.OPTION_CLOSEST) ?: frame
                }
                frame ?: throw IllegalStateException("No frame")
                bmp = scaleDown(frame, maxSide)
            } finally {
                r.release()
            }
        } else {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            ctx.contentResolver.openInputStream(uri)!!.use { BitmapFactory.decodeStream(it, null, bounds) }
            var sample = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxSide) sample *= 2
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            val decoded = ctx.contentResolver.openInputStream(uri)!!.use { BitmapFactory.decodeStream(it, null, opts) }
                ?: throw IllegalStateException("Not an image")
            bmp = scaleDown(decoded, maxSide)
        }
        val bytes = ByteArrayOutputStream().use { bmp.compress(Bitmap.CompressFormat.JPEG, 85, it); it.toByteArray() }
        return mapOf("bytes" to bytes, "duration" to duration)
    }

    /** True when a frame is (almost) all black, judged from a coarse 8×8 sample. */
    private fun isDark(b: Bitmap): Boolean {
        var sum = 0
        for (y in 0 until 8) for (x in 0 until 8) {
            val c = b.getPixel(b.width * (2 * x + 1) / 16, b.height * (2 * y + 1) / 16)
            sum += ((c shr 16 and 0xFF) + (c shr 8 and 0xFF) + (c and 0xFF)) / 3
        }
        return sum / 64 < 18
    }

    private fun scaleDown(b: Bitmap, maxSide: Int): Bitmap {
        val side = maxOf(b.width, b.height)
        if (side <= maxSide) return b
        val f = maxSide.toFloat() / side
        return Bitmap.createScaledBitmap(b, (b.width * f).toInt().coerceAtLeast(1), (b.height * f).toInt().coerceAtLeast(1), true)
    }

    /** Copies a status into Pictures/Vidora or Movies/Vidora; returns the new file's URI. */
    fun save(ctx: Context, uri: Uri, name: String, mime: String): String {
        val video = mime.startsWith("video/")
        val folder = if (video) Environment.DIRECTORY_MOVIES else Environment.DIRECTORY_PICTURES
        val resolver = ctx.contentResolver
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val collection = if (video) MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            else MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, "Status_$name")
                put(MediaStore.MediaColumns.MIME_TYPE, mime)
                put(MediaStore.MediaColumns.RELATIVE_PATH, "$folder/${MediaSaver.ALBUM}")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val target = resolver.insert(collection, values) ?: throw IllegalStateException("Could not create the file.")
            try {
                resolver.openOutputStream(target)!!.use { out -> resolver.openInputStream(uri)!!.use { it.copyTo(out) } }
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                resolver.update(target, values, null, null)
            } catch (e: Exception) {
                resolver.delete(target, null, null)
                throw e
            }
            return target.toString()
        }
        @Suppress("DEPRECATION")
        val dir = File(Environment.getExternalStoragePublicDirectory(folder), MediaSaver.ALBUM).apply { mkdirs() }
        val file = File(dir, "Status_$name")
        file.outputStream().use { out -> resolver.openInputStream(uri)!!.use { it.copyTo(out) } }
        android.media.MediaScannerConnection.scanFile(ctx, arrayOf(file.absolutePath), arrayOf(mime), null)
        return Uri.fromFile(file).toString()
    }
}
