package com.savevideos.save_videos

import android.content.Context
import android.util.Log
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/** One download in the queue. */
class Job(
    val id: String,
    val url: String,
    var options: List<List<String>>,
    var infoPath: String?,
    var title: String,
    var thumbnail: String?,
    var quality: String,
    val audio: Boolean,
    val treeUri: String?,
    val source: String,
) {
    /** queued, waiting_wifi, running, saving, paused, done, failed, cancelled */
    @Volatile var state = "queued"
    @Volatile var progress = 0f
    @Volatile var eta = -1L
    @Volatile var error: String? = null
    @Volatile var resultUri: String? = null
    @Volatile var resultMime: String? = null
    @Volatile var stopReason: String? = null // "pause" or "cancel" while running

    /** Queued straight from a link, before any lookup: take title/thumbnail from yt-dlp. */
    var needsDetails = false

    /** A picture, fetched directly instead of through yt-dlp. */
    var image = false

    /** Recovery steps already used, so each is tried once. */
    val tried = HashSet<String>()

    val isActive get() = state == "queued" || state == "waiting_wifi" || state == "running" || state == "saving"

    fun toMap(): Map<String, Any?> = mapOf(
        "id" to id, "title" to title, "thumbnail" to thumbnail, "quality" to quality,
        "audio" to audio, "state" to state, "progress" to progress.toDouble(), "eta" to eta,
        "error" to error, "uri" to resultUri, "mime" to resultMime,
    )
}

/**
 * The single download queue used by the app and the share popup. Runs up to
 * N jobs at once, honours Wi-Fi-only and speed limit settings, supports
 * pause/resume (yt-dlp continues .part files), and saves finished files.
 */
object JobManager {
    private val SUB_OPTIONS = setOf("--write-subs", "--write-auto-subs", "--sub-langs", "--embed-subs", "--convert-subs")

    private val jobs = CopyOnWriteArrayList<Job>()
    private val pool = Executors.newCachedThreadPool()
    private val counter = AtomicInteger()
    private lateinit var app: Context
    private var watchingNetwork = false

    /** Called (from worker threads) whenever the queue changes. */
    val listeners = CopyOnWriteArrayList<() -> Unit>()
    /** Called when a finished download lands in the library. */
    val libraryListeners = CopyOnWriteArrayList<() -> Unit>()

    fun init(ctx: Context) {
        if (!::app.isInitialized) app = ctx.applicationContext
    }

    fun newId() = "job_${System.currentTimeMillis()}_${counter.incrementAndGet()}"

    fun enqueue(ctx: Context, job: Job) {
        init(ctx)
        jobs.add(job)
        DownloadService.ensureRunning(app)
        schedule()
    }

    fun snapshot(): List<Map<String, Any?>> = jobs.map { it.toMap() }
    fun hasActive() = jobs.any { it.isActive }
    fun activeJobs() = jobs.filter { it.isActive }

    fun pause(id: String) {
        val job = find(id) ?: return
        when (job.state) {
            "running" -> { job.stopReason = "pause"; Ytdl.cancel(id) }
            "queued", "waiting_wifi" -> { job.state = "paused"; changed() }
        }
    }

    fun pauseAll() = jobs.filter { it.isActive }.forEach { pause(it.id) }

    fun resume(ctx: Context, id: String) {
        init(ctx)
        val job = find(id) ?: return
        if (job.state == "paused" || job.state == "failed") {
            job.state = "queued"
            job.error = null
            DownloadService.ensureRunning(app)
            schedule()
        }
    }

    fun cancel(id: String) {
        val job = find(id) ?: return
        if (job.state == "running") {
            job.stopReason = "cancel"
            Ytdl.cancel(id)
        } else if (job.state != "done") {
            job.state = "cancelled"
            Ytdl.jobDir(app, id).deleteRecursively()
            changed()
        }
    }

    /** Removes a finished/failed/cancelled/paused job from the list. */
    fun remove(id: String) {
        val job = find(id) ?: return
        if (job.state == "running" || job.state == "saving") return
        jobs.remove(job)
        if (job.state != "done") Ytdl.jobDir(app, id).deleteRecursively()
        changed()
    }

    fun clearFinished() {
        jobs.removeAll { it.state == "done" || it.state == "cancelled" }
        changed()
    }

    private fun find(id: String) = jobs.firstOrNull { it.id == id }

    /** Starts as many waiting jobs as the settings allow. */
    @Synchronized
    fun schedule() {
        if (!::app.isInitialized) return
        val prefs = Prefs.load(app)
        val networkOk = !prefs.wifiOnly || Prefs.onUnmeteredNetwork(app)
        var slots = prefs.parallel - jobs.count { it.state == "running" || it.state == "saving" }
        for (job in jobs) {
            if (job.state != "queued" && job.state != "waiting_wifi") continue
            if (!networkOk) {
                job.state = "waiting_wifi"
                continue
            }
            if (job.state == "waiting_wifi") job.state = "queued"
            if (slots <= 0) continue
            slots--
            start(job, prefs)
        }
        if (!networkOk && jobs.any { it.state == "waiting_wifi" }) watchNetwork()
        changed()
    }

    private fun start(job: Job, prefs: DlPrefs) {
        job.state = "running"
        job.stopReason = null
        pool.execute {
            try {
                val options = job.options.toMutableList()
                // A direct file the browser found: its server expects the same browser identity.
                if (job.url != job.source) options.addAll(Recovery.browserHeaders(job.url, job.source))
                if (job.needsDetails) options.add(listOf("--write-info-json"))
                var last = 0L
                var file = if (job.image) {
                    ImageDownload.fetch(job.url, job.source, Ytdl.jobDir(app, job.id))
                } else Ytdl.download(app, job.url, job.id, options, job.infoPath) { p, eta ->
                    job.progress = p
                    job.eta = eta
                    val now = System.currentTimeMillis()
                    if (now - last > 400) { last = now; changed() }
                }
                // A trimmed clip with subtitles: line them up with the cut (see ClipSubtitles).
                val section = options.firstOrNull { it.firstOrNull() == "--download-sections" }?.getOrNull(1)
                val subLang = options.firstOrNull { it.firstOrNull() == "--sub-langs" }?.getOrNull(1)
                if (section != null && subLang != null && options.none { it.firstOrNull() == "--embed-subs" }) {
                    file = ClipSubtitles.embed(app, file, Ytdl.jobDir(app, job.id), section, subLang)
                }

                job.state = "saving"
                if (job.needsDetails) readDetails(job)
                changed()
                // A direct address has a meaningless file name: use the post's title.
                val name = if (job.url != job.source) MediaSaver.titledName(job.title, file)
                else MediaSaver.displayName(file)
                val mime = MediaSaver.mimeFor(name.substringAfterLast('.', "mp4"))
                val audio = job.audio || mime.startsWith("audio/")
                val size = file.length()
                val uri = MediaSaver.save(app, file, name, mime, audio, job.treeUri)
                Ytdl.jobDir(app, job.id).deleteRecursively()

                MediaSaver.addToLibrary(app, JSONObject().apply {
                    put("id", job.id)
                    put("title", job.title)
                    put("uri", uri)
                    put("mime", mime)
                    put("quality", job.quality)
                    put("size", size)
                    put("created", SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS", Locale.US).format(Date()))
                    put("source", job.source)
                    put("thumb", job.thumbnail ?: JSONObject.NULL)
                    put("audio", audio)
                })
                job.resultUri = uri
                job.resultMime = mime
                job.progress = 100f
                job.state = "done"
                libraryListeners.forEach { it() }
                Notifier.done(app, job)
            } catch (e: Exception) {
                when (job.stopReason) {
                    "pause" -> job.state = "paused" // keep the .part files for resume
                    "cancel" -> {
                        job.state = "cancelled"
                        Ytdl.jobDir(app, job.id).deleteRecursively()
                    }
                    else -> {
                        val msg = e.message ?: ""
                        Log.w("SaveVideos", "download failed: ${Ytdl.shortError(e)}  ${job.url}")
                        if (Recovery.retry(app, job, msg)) {
                            job.state = "queued"
                            job.progress = 0f
                        } else if (msg.contains("subtitles", ignoreCase = true) && job.options.any { it.firstOrNull() in SUB_OPTIONS }) {
                            // Subtitles are a bonus: YouTube often rate-limits them (HTTP 429).
                            // Retry the same job without them rather than losing the video.
                            job.options = job.options.filter { it.firstOrNull() !in SUB_OPTIONS }
                            job.quality = job.quality + " · no subtitles"
                            job.state = "queued"
                        } else {
                            job.state = "failed"
                            job.error = Ytdl.shortError(e)
                            Notifier.failed(app, job)
                        }
                    }
                }
            } finally {
                job.stopReason = null
                schedule()
            }
        }
    }

    /** Title and thumbnail for a job queued without a lookup. */
    private fun readDetails(job: Job) {
        try {
            val file = Ytdl.jobDir(app, job.id).listFiles()?.firstOrNull { it.name.endsWith(".info.json") } ?: return
            val j = JSONObject(file.readText())
            j.optString("title").trim().takeIf { it.isNotEmpty() }?.let { job.title = it.take(200) }
            j.optString("thumbnail").takeIf { it.startsWith("http") }?.let { job.thumbnail = it }
        } catch (e: Exception) {
            Log.w("SaveVideos", "no details for ${job.url}", e)
        }
    }

    /** Re-check the queue when the phone joins Wi-Fi. */
    private fun watchNetwork() {
        if (watchingNetwork) return
        watchingNetwork = true
        val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                if (jobs.any { it.state == "waiting_wifi" }) schedule()
            }
        })
    }

    private fun changed() = listeners.forEach { it() }
}
