package com.savevideos.save_videos

import android.content.Context
import android.util.Log
import android.webkit.CookieManager

/**
 * What to try when a download fails, before showing an error. Each step is used
 * at most once per job, and only when the message suggests it can help.
 */
object Recovery {
    private const val TAG = "SaveVideos"
    private const val MOBILE_UA =
        "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Mobile Safari/537.36"

    /** For a direct file URL found by the hidden browser: send what the browser would. */
    fun browserHeaders(url: String, page: String): List<List<String>> {
        val out = mutableListOf(listOf("--user-agent", MOBILE_UA), listOf("--referer", page))
        val cookies = try {
            CookieManager.getInstance().getCookie(url) ?: CookieManager.getInstance().getCookie(page)
        } catch (e: Exception) {
            null
        }
        if (!cookies.isNullOrEmpty()) out.add(listOf("--add-headers", "Cookie:$cookies"))
        return out
    }

    private fun String.has(vararg parts: String) = parts.any { contains(it, ignoreCase = true) }

    /** Changes [job] for another attempt; false when there is nothing left to try. */
    fun retry(ctx: Context, job: Job, message: String): Boolean {
        // These can't be fixed by trying again.
        if (message.has("No space left", "Private video", "has been removed", "Video unavailable")) return false

        fun once(step: String): Boolean = job.tried.add(step).also { if (it) Log.i(TAG, "retrying: $step") }

        // 1. The lookup saved earlier holds temporary links: start over from the page.
        if (job.infoPath != null && once("fresh lookup")) {
            job.infoPath = null
            return true
        }
        if (message.has("Requested format is not available") && once("any format")) {
            val i = job.options.indexOfFirst { it.firstOrNull() == "-f" }
            if (i >= 0) {
                val fallback = if (job.audio) "ba/b" else "bv*+ba/b"
                job.options = job.options.toMutableList().also { it[i] = listOf("-f", fallback) }
                return true
            }
        }
        if (message.has("thumbnail") && once("no cover art")) {
            job.options = job.options.filter { it.firstOrNull() != "--embed-thumbnail" }
            return true
        }
        // 2. Sites change often; a newer yt-dlp usually has the fix.
        if (Ytdl.looksOutdated(message) && once("update engine")) {
            Ytdl.updateIfStale(ctx)
            return true
        }
        // 3. A dropped connection or a busy server.
        if (message.has("timed out", "Connection reset", "Connection aborted", "Temporary failure", "HTTP Error 5",
                "HTTP Error 429", "Unable to download", "IncompleteRead", "Remote end closed") && once("network")
        ) {
            Thread.sleep(3000)
            return true
        }
        return false
    }
}
