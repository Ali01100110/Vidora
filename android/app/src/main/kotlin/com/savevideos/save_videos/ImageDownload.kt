package com.savevideos.save_videos

import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/** Pictures are plain files; yt-dlp only accepts audio and video. */
object ImageDownload {
    private val types = mapOf("image/jpeg" to "jpg", "image/png" to "png", "image/webp" to "webp", "image/gif" to "gif")

    fun fetch(url: String, page: String, dir: File): File {
        dir.mkdirs()
        val connection = URL(url).openConnection() as HttpURLConnection
        try {
            connection.connectTimeout = 20_000
            connection.readTimeout = 30_000
            Recovery.browserHeaders(url, page).forEach {
                when (it[0]) {
                    "--user-agent" -> connection.setRequestProperty("User-Agent", it[1])
                    "--referer" -> connection.setRequestProperty("Referer", it[1])
                }
            }
            if (connection.responseCode !in 200..299) {
                throw IllegalStateException("ERROR: unable to download image: HTTP Error ${connection.responseCode}")
            }
            val type = connection.contentType?.substringBefore(';')?.trim()?.lowercase()
            val ext = types[type] ?: throw IllegalStateException("ERROR: the link did not give a picture ($type)")
            val file = File(dir, "photo.$ext")
            connection.inputStream.use { input -> file.outputStream().use { input.copyTo(it) } }
            return file
        } finally {
            connection.disconnect()
        }
    }
}
