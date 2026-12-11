package com.savevideos.save_videos

import android.content.Context
import android.os.SystemClock
import android.util.Log
import com.yausername.ffmpeg.FFmpeg
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLRequest
import java.io.File
import java.util.concurrent.locks.ReentrantReadWriteLock
import kotlin.concurrent.read
import kotlin.concurrent.write

/** yt-dlp wrapper shared by the app, the share popup and the download service. */
object Ytdl {
    @Volatile private var initialized = false
    private val initLock = Any()

    /** Downloads/info take the read lock; updating yt-dlp takes the write lock. */
    private val lock = ReentrantReadWriteLock()

    /** First call unpacks Python + yt-dlp + ffmpeg, which takes a few seconds. */
    fun ensureInit(ctx: Context) {
        if (initialized) return
        synchronized(initLock) {
            if (initialized) return
            YoutubeDL.getInstance().init(ctx.applicationContext)
            FFmpeg.getInstance().init(ctx.applicationContext)
            initialized = true
        }
    }

    /**
     * yt-dlp's own cache (YouTube player code, signature solutions). The library
     * passes --no-cache-dir unless we name a folder, which made every lookup
     * re-download and re-solve YouTube's player script: the slowest part on a phone.
     */
    private fun cacheDir(ctx: Context) = File(ctx.filesDir, "ytdlp-cache").apply { mkdirs() }.absolutePath

    /** Returns yt-dlp's JSON, and saves it so the download can skip re-extracting. */
    /**
     * [fast] uses YouTube's android_vr client: ~3.5 s instead of ~18 s because it
     * skips the player JavaScript challenge (solved by QuickJS, slow on phones),
     * but YouTube only gives it 360p + audio. The app shows that first, then the
     * full lookup's list when it arrives.
     */
    fun getInfo(ctx: Context, url: String, fast: Boolean = false): Map<String, String> =
        try {
            lookUp(ctx, url, fast)
        } catch (e: Exception) {
            // Sites change often: an out-of-date engine is the usual reason a link isn't recognised.
            if (fast || !looksOutdated(e.message.orEmpty()) || !updateIfStale(ctx)) throw e
            Log.i("SaveVideos", "lookup failed (${shortError(e)}): engine updated, trying again")
            lookUp(ctx, url, fast)
        }

    fun looksOutdated(message: String) = !message.contains("/photo/") && listOf(
        "Unable to extract", "Unsupported URL", "HTTP Error 403", "Sign in to confirm", "nsig",
        "Please report this issue",
    ).any { message.contains(it, ignoreCase = true) }

    @Volatile private var lastUpdate = 0L

    /** Updates yt-dlp unless that happened in the last hour (or updates are off). True if it ran. */
    @Synchronized
    fun updateIfStale(ctx: Context): Boolean {
        if (!Prefs.load(ctx).autoUpdate || System.currentTimeMillis() - lastUpdate < 3_600_000) return false
        return try {
            update(ctx, true)
            true
        } catch (e: Exception) {
            Log.w("SaveVideos", "engine update failed", e)
            false
        }
    }

    private fun lookUp(ctx: Context, url: String, fast: Boolean): Map<String, String> {
        ensureInit(ctx)
        val json = lock.read {
            val request = YoutubeDLRequest(url).apply {
                addOption("-J")
                addOption("--no-playlist") // a watch?v=…&list=… link means the one video
                addOption("--flat-playlist") // playlist links: list entries without resolving each
                addOption("-I", ":500")
                addOption("--no-warnings")
                addOption("--socket-timeout", "20")
                addOption("--cache-dir", cacheDir(ctx))
                if (fast) addOption("--extractor-args", "youtube:player_client=android_vr")
            }
            val t0 = SystemClock.elapsedRealtime()
            YoutubeDL.getInstance().execute(request).out.also {
                Log.i("SaveVideos", "getInfo${if (fast) " (fast)" else ""} ${SystemClock.elapsedRealtime() - t0} ms  $url")
            }
        }
        val dir = File(ctx.cacheDir, "info").apply { mkdirs() }
        dir.listFiles()?.filter { System.currentTimeMillis() - it.lastModified() > 3_600_000 }
            ?.forEach { it.delete() }
        val file = File(dir, "${System.nanoTime()}.json") // fast + full lookups run at the same time
        file.writeText(json)
        return mapOf("json" to json, "path" to file.absolutePath)
    }

    /** Each job gets its own folder; partial files there let a paused job resume. */
    fun jobDir(ctx: Context, id: String) = File(ctx.cacheDir, "ytdl/$id")

    private val mediaExt = setOf(
        "mp4", "m4v", "mov", "webm", "mkv", "3gp", "avi", "flv", "ts",
        "mp3", "m4a", "aac", "opus", "ogg", "wav", "flac",
    )

    /** Downloads into the job's folder (continuing any partial files); returns the finished file. */
    fun download(
        ctx: Context,
        url: String,
        id: String,
        options: List<List<String>>,
        infoPath: String?,
        onProgress: (Float, Long) -> Unit,
    ): File {
        val outDir = jobDir(ctx, id).apply { mkdirs() }
        ensureInit(ctx)
        val request = YoutubeDLRequest(url).apply {
            for (opt in options) {
                if (opt.size >= 2) addOption(opt[0], opt[1]) else addOption(opt[0])
            }
            // Reuse the info we already fetched: skips a full second extraction.
            if (infoPath != null && File(infoPath).exists()) addOption("--load-info-json", infoPath)
            addOption("--no-playlist")
            addOption("--no-mtime")
            addOption("--no-warnings")
            addOption("--concurrent-fragments", "4")
            addOption("--retries", "5")
            addOption("--fragment-retries", "5")
            addOption("--extractor-retries", "3")
            addOption("--socket-timeout", "20")
            addOption("--cache-dir", cacheDir(ctx))
            addOption("-o", "${outDir.absolutePath}/%(title).80B [%(id)s].%(ext)s")
        }
        val t0 = SystemClock.elapsedRealtime()
        var first = -1L
        lock.read {
            YoutubeDL.getInstance().execute(request, id) { progress, eta, _ ->
                if (first < 0 && progress > 0) {
                    first = SystemClock.elapsedRealtime() - t0
                    Log.i("SaveVideos", "download first bytes after $first ms (info json: ${infoPath != null})")
                }
                onProgress(progress, eta)
            }
        }
        Log.i("SaveVideos", "download done in ${SystemClock.elapsedRealtime() - t0} ms")
        // Ignore leftovers: subtitles, thumbnails, partial streams.
        return outDir.listFiles()
            ?.filter { it.isFile && it.extension.lowercase() in mediaExt && !it.name.contains(".part") }
            ?.maxByOrNull { it.length() }
            ?: throw IllegalStateException("yt-dlp finished but no file was found.")
    }

    fun cancel(id: String): Boolean = try {
        YoutubeDL.getInstance().destroyProcessById(id)
    } catch (e: Exception) {
        false
    }

    fun update(ctx: Context, nightly: Boolean): String {
        ensureInit(ctx)
        val channel = if (nightly) YoutubeDL.UpdateChannel.NIGHTLY else YoutubeDL.UpdateChannel.STABLE
        return lock.write {
            YoutubeDL.getInstance().updateYoutubeDL(ctx.applicationContext, channel)?.toString().also {
                lastUpdate = System.currentTimeMillis()
            } ?: "UNKNOWN"
        }
    }

    fun version(ctx: Context): String? {
        ensureInit(ctx)
        return YoutubeDL.getInstance().version(ctx.applicationContext)
    }

    /** "ERROR: [instagram] abc: Requested content…" → "Requested content…" */
    fun shortError(e: Throwable): String {
        val raw = e.message ?: e.toString()
        val line = raw.lines().lastOrNull { it.contains("ERROR") } ?: raw.lines().first()
        return line.replace(Regex("^.*?ERROR:\\s*"), "").trim().take(160)
    }
}
