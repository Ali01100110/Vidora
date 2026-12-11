package com.savevideos.save_videos

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.view.ViewGroup
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Collections
import java.util.concurrent.Executors

/**
 * The "save_videos/native" channel, shared by MainActivity (the full app) and
 * ShareActivity (the popup over other apps).
 */
class NativeHandler(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    companion object {
        const val PICK_FOLDER = 4711
        const val PERMISSIONS = 4712
        const val DELETE_REQUEST = 4713
        const val STATUS_FOLDER = 4714
        private const val MOBILE_UA =
            "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) " +
                "Chrome/131.0.0.0 Mobile Safari/537.36"

        fun sharedTextOf(intent: Intent?): String? =
            if (intent?.action == Intent.ACTION_SEND && intent.type == "text/plain")
                intent.getStringExtra(Intent.EXTRA_TEXT)
            else null
    }

    private val channel = MethodChannel(messenger, "save_videos/native")
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newCachedThreadPool()

    /** Link shared in before Flutter asked for it. */
    var pendingShared: String? = null
    /** Tab to open (from a notification tap) before Flutter asked for it. */
    var pendingTab: String? = null

    private var pendingFolderResult: MethodChannel.Result? = null
    private var afterPermissions: (() -> Unit)? = null
    private var pendingDelete: Pair<List<String>, MethodChannel.Result>? = null
    private var pendingDeleteAsked: List<String> = emptyList()

    private var jobsPushQueued = false
    private val jobsListener: () -> Unit = { pushJobs() }
    private val libraryListener: () -> Unit = { main.post { channel.invokeMethod("libraryChanged", null) } }

    init {
        channel.setMethodCallHandler(this)
        JobManager.init(activity)
        JobManager.listeners.add(jobsListener)
        JobManager.libraryListeners.add(libraryListener)
    }

    fun dispose() {
        JobManager.listeners.remove(jobsListener)
        JobManager.libraryListeners.remove(libraryListener)
        channel.setMethodCallHandler(null)
        worker.shutdown()
    }

    fun onShared(text: String?) {
        if (text != null) channel.invokeMethod("shared", text)
    }

    fun onOpenTab(tab: String?) {
        if (tab != null) channel.invokeMethod("openTab", tab)
    }

    /** Sends the whole queue to Dart, at most ~3 times a second. */
    private fun pushJobs() {
        if (jobsPushQueued) return
        jobsPushQueued = true
        main.postDelayed({
            jobsPushQueued = false
            channel.invokeMethod("jobsChanged", JobManager.snapshot())
        }, 300)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctx = activity.applicationContext
        when (call.method) {
            "getInitialShared" -> { result.success(pendingShared); pendingShared = null }
            "takeLaunchTab" -> { result.success(pendingTab); pendingTab = null }
            "warmUp" -> background(result, "INIT_FAILED") { Ytdl.ensureInit(ctx); true }
            "contentLength" -> background(result, "HEAD_FAILED") { contentLength(call.argument<String>("url")!!) }
            "getInfo" -> background(result, "INFO_FAILED") {
                Ytdl.getInfo(ctx, call.argument<String>("url")!!, call.argument<Boolean>("fast") ?: false)
            }

            // ---- queue
            "enqueue" -> enqueue(call, result)
            "jobs" -> result.success(JobManager.snapshot())
            "pauseJob" -> { JobManager.pause(call.argument<String>("id")!!); result.success(true) }
            "resumeJob" -> { JobManager.resume(ctx, call.argument<String>("id")!!); result.success(true) }
            "cancelJob" -> { JobManager.cancel(call.argument<String>("id")!!); result.success(true) }
            "removeJob" -> { JobManager.remove(call.argument<String>("id")!!); result.success(true) }
            "clearFinished" -> { JobManager.clearFinished(); result.success(true) }
            "reschedule" -> { JobManager.schedule(); result.success(true) }

            // ---- pages, files, folders
            "webExtract" -> webExtract(call.argument<String>("url")!!, result)
            "pickFolder" -> pickFolder(result)
            "open" -> uiAction(result) {
                activity.startActivity(Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(Uri.parse(call.argument<String>("uri")!!), call.argument<String>("mime"))
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                })
            }
            "share" -> uiAction(result) {
                val send = Intent(Intent.ACTION_SEND).apply {
                    type = call.argument<String>("mime")
                    putExtra(Intent.EXTRA_STREAM, Uri.parse(call.argument<String>("uri")!!))
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                activity.startActivity(Intent.createChooser(send, null))
            }
            "deleteUris" -> deleteUris(call.argument<List<String>>("uris")!!, result)
            "exists" -> background(result, "EXISTS_FAILED") {
                try {
                    ctx.contentResolver.openFileDescriptor(Uri.parse(call.argument<String>("uri")!!), "r")
                        ?.use { true } ?: false
                } catch (e: Exception) {
                    false
                }
            }
            "storageInfo" -> background(result, "STORAGE_FAILED") {
                val st = StatFs(Environment.getExternalStorageDirectory().path)
                mapOf("free" to st.availableBytes, "total" to st.totalBytes)
            }
            "scanExisting" -> withPermissions(mediaReadPermissions()) {
                background(result, "SCAN_FAILED") { MediaSaver.scanExisting(ctx) }
            }

            // ---- yt-dlp maintenance
            // ---- WhatsApp statuses
            "statusSources" -> background(result, "STATUS_FAILED") { StatusSaver.sources(ctx) }
            "statusGrant" -> grantStatusFolder(call.argument<String>("key")!!, result)
            "statusList" -> background(result, "STATUS_FAILED") { StatusSaver.list(ctx) }
            "statusThumb" -> background(result, "THUMB_FAILED") {
                StatusSaver.thumbnail(
                    ctx, Uri.parse(call.argument<String>("uri")!!),
                    call.argument<Boolean>("video") ?: false, call.argument<Int>("size") ?: 360,
                )
            }
            "statusSave" -> background(result, "SAVE_FAILED") {
                StatusSaver.save(
                    ctx, Uri.parse(call.argument<String>("uri")!!),
                    call.argument<String>("name")!!, call.argument<String>("mime")!!,
                )
            }
            "update" -> background(result, "UPDATE_FAILED") {
                Ytdl.update(ctx, call.argument<String>("channel") != "stable")
            }
            "version" -> background(result, "VERSION_FAILED") { Ytdl.version(ctx) }
            "appVersion" -> result.success(
                ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName
            )
            "finish" -> {
                result.success(true)
                activity.finish()
                @Suppress("DEPRECATION")
                activity.overridePendingTransition(0, android.R.anim.fade_out)
            }
            else -> result.notImplemented()
        }
    }

    // ---------------------------------------------------------------- helpers

    private fun background(result: MethodChannel.Result, code: String, work: () -> Any?) {
        worker.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Exception) {
                main.post { result.error(code, e.message ?: e.toString(), null) }
            }
        }
    }

    private fun uiAction(result: MethodChannel.Result, action: () -> Unit) {
        try {
            action()
            result.success(true)
        } catch (e: Exception) {
            result.error("ACTION_FAILED", e.message ?: e.toString(), null)
        }
    }

    // ------------------------------------------------------------ permissions

    private fun mediaReadPermissions(): Array<String> =
        if (Build.VERSION.SDK_INT >= 33)
            arrayOf(Manifest.permission.READ_MEDIA_VIDEO, Manifest.permission.READ_MEDIA_AUDIO)
        else arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)

    /** Asks for any missing [perms], then runs [then] whether or not they were granted. */
    private fun withPermissions(perms: Array<String>, then: () -> Unit) {
        val missing = perms.filter { activity.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) {
            then()
        } else {
            afterPermissions = then
            activity.requestPermissions(missing.toTypedArray(), PERMISSIONS)
        }
    }

    fun onPermissionsResult(requestCode: Int) {
        if (requestCode != PERMISSIONS) return
        val next = afterPermissions ?: return
        afterPermissions = null
        next()
    }

    // ------------------------------------------------------------------ queue

    private fun enqueue(call: MethodCall, result: MethodChannel.Result) {
        val job = Job(
            id = JobManager.newId(),
            url = call.argument<String>("url")!!,
            options = call.argument<List<List<String>>>("options") ?: emptyList(),
            infoPath = call.argument<String>("infoPath"),
            title = call.argument<String>("title") ?: "Video",
            thumbnail = call.argument<String>("thumbnail"),
            quality = call.argument<String>("quality") ?: "",
            audio = call.argument<Boolean>("audio") ?: false,
            treeUri = call.argument<String>("treeUri"),
            source = call.argument<String>("source") ?: "",
        ).apply {
            needsDetails = call.argument<Boolean>("needsDetails") ?: false
            image = call.argument<Boolean>("image") ?: false
        }
        val start = {
            try {
                JobManager.enqueue(activity, job)
                result.success(job.id)
            } catch (e: Exception) {
                result.error("ENQUEUE_FAILED", e.message, null)
            }
        }
        // Android 13+: ask once so the progress notification is visible.
        if (Build.VERSION.SDK_INT >= 33) withPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), start)
        else start()
    }

    // ----------------------------------------------------------------- delete

    /**
     * Deletes files. Returns the URIs that are now gone. Files the app doesn't
     * own (e.g. from before a reinstall) need the user's OK on Android 11+,
     * so those are collected into one system confirmation dialog.
     */
    private fun deleteUris(uris: List<String>, result: MethodChannel.Result) {
        worker.execute {
            val resolver = activity.contentResolver
            val gone = mutableListOf<String>()
            val needsConsent = mutableListOf<String>()
            for (s in uris) {
                val uri = Uri.parse(s)
                try {
                    if (DocumentsContract.isDocumentUri(activity, uri)) {
                        if (DocumentsContract.deleteDocument(resolver, uri)) gone.add(s)
                    } else {
                        resolver.delete(uri, null, null) // 0 rows = already gone
                        gone.add(s)
                    }
                } catch (e: SecurityException) {
                    needsConsent.add(s)
                } catch (e: Exception) {
                    // e.g. document already deleted
                    if (!existsQuietly(uri)) gone.add(s)
                }
            }
            main.post {
                if (needsConsent.isNotEmpty() && Build.VERSION.SDK_INT >= 30) {
                    pendingDelete = gone to result
                    pendingDeleteAsked = needsConsent
                    val pi = MediaStore.createDeleteRequest(resolver, needsConsent.map { Uri.parse(it) })
                    @Suppress("DEPRECATION")
                    activity.startIntentSenderForResult(pi.intentSender, DELETE_REQUEST, null, 0, 0, 0)
                } else {
                    result.success(gone)
                }
            }
        }
    }

    /** File size of a direct link from a HEAD request (null if the server won't say). */
    private fun contentLength(url: String): Long? {
        val conn = java.net.URL(url).openConnection() as java.net.HttpURLConnection
        return try {
            conn.requestMethod = "HEAD"
            conn.connectTimeout = 5000
            conn.readTimeout = 5000
            conn.setRequestProperty("User-Agent", MOBILE_UA)
            conn.instanceFollowRedirects = true
            conn.connect()
            conn.contentLengthLong.takeIf { conn.responseCode in 200..299 && it > 0 }
        } finally {
            conn.disconnect()
        }
    }

    private fun existsQuietly(uri: Uri) = try {
        activity.contentResolver.openFileDescriptor(uri, "r")?.use { true } ?: false
    } catch (e: Exception) {
        false
    }

    // ------------------------------------------------------- activity results

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        when (requestCode) {
            DELETE_REQUEST -> {
                val (gone, result) = pendingDelete ?: return
                pendingDelete = null
                result.success(if (resultCode == Activity.RESULT_OK) gone + pendingDeleteAsked else gone)
            }
            PICK_FOLDER -> onFolderPicked(resultCode, data)
            STATUS_FOLDER -> onStatusFolderPicked(resultCode, data)
        }
    }

    // ------------------------------------------------------- browser fallback

    /**
     * Loads [url] in a hidden, logged-out WebView (like a normal mobile browser),
     * then returns the page HTML, <video> sources and any .mp4 requests it saw.
     */
    @SuppressLint("SetJavaScriptEnabled")
    private fun webExtract(url: String, result: MethodChannel.Result) {
        val media = Collections.synchronizedSet(LinkedHashSet<String>())
        val root = activity.window.decorView as ViewGroup
        val wv = WebView(activity)
        var finished = false
        var grabScheduled = false

        fun finish(payload: String?) {
            if (finished) return
            finished = true
            root.removeView(wv)
            wv.stopLoading()
            wv.destroy()
            result.success(mapOf("page" to payload, "media" to media.toList()))
        }

        fun grab() {
            if (finished) return
            wv.evaluateJavascript(
                """
                (function(){
                  var vids=[].slice.call(document.querySelectorAll('video'))
                    .map(function(v){return v.currentSrc||v.src||''}).filter(Boolean);
                  return JSON.stringify({html:document.documentElement.outerHTML,videos:vids,title:document.title});
                })()
                """.trimIndent()
            ) { value -> finish(value) }
        }

        wv.layoutParams = ViewGroup.LayoutParams(2, 2)
        wv.alpha = 0f
        root.addView(wv)
        wv.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            mediaPlaybackRequiresUserGesture = false
            userAgentString = MOBILE_UA
        }
        wv.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(view: WebView?, request: WebResourceRequest?): WebResourceResponse? {
                val u = request?.url ?: return null
                val path = u.path ?: ""
                if (path.endsWith(".mp4") || path.endsWith(".webm") || path.endsWith(".m4v")) media.add(u.toString())
                return null
            }

            override fun onPageFinished(view: WebView?, pageUrl: String?) {
                if (!grabScheduled) {
                    grabScheduled = true
                    main.postDelayed({ grab() }, 3500)
                }
            }
        }
        main.postDelayed({ grab() }, 20_000) // hard timeout
        wv.loadUrl(url)
    }

    // ------------------------------------------------------ WhatsApp status

    private var pendingStatusResult: MethodChannel.Result? = null

    private fun grantStatusFolder(key: String, result: MethodChannel.Result) {
        pendingStatusResult?.success("cancelled")
        pendingStatusResult = result
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(StatusSaver.pickerIntent(StatusSaver.source(key)), STATUS_FOLDER)
        } catch (e: Exception) {
            pendingStatusResult = null
            result.error("STATUS_FAILED", e.message, null)
        }
    }

    /** "ok", "cancelled" or "wrong_folder" (the user picked some other folder). */
    private fun onStatusFolderPicked(resultCode: Int, data: Intent?) {
        val result = pendingStatusResult ?: return
        pendingStatusResult = null
        val tree = data?.data
        if (resultCode != Activity.RESULT_OK || tree == null) return result.success("cancelled")
        if (!StatusSaver.isStatusFolder(tree)) return result.success("wrong_folder")
        try {
            activity.contentResolver.takePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            result.success("ok")
        } catch (e: Exception) {
            result.error("STATUS_FAILED", e.message, null)
        }
    }

    // ------------------------------------------------------------- folders

    private fun pickFolder(result: MethodChannel.Result) {
        pendingFolderResult?.success(null)
        pendingFolderResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
            )
        }
        @Suppress("DEPRECATION")
        activity.startActivityForResult(intent, PICK_FOLDER)
    }

    private fun onFolderPicked(resultCode: Int, data: Intent?) {
        val result = pendingFolderResult ?: return
        pendingFolderResult = null
        val tree = data?.data
        if (resultCode != Activity.RESULT_OK || tree == null) {
            result.success(null)
            return
        }
        try {
            activity.contentResolver.takePersistableUriPermission(
                tree, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
            result.success(mapOf("uri" to tree.toString(), "name" to folderLabel(tree)))
        } catch (e: Exception) {
            result.error("PICK_FAILED", e.message, null)
        }
    }

    /** "primary:Download/Videos" → "Download/Videos"; SD cards show as "SD card/…". */
    private fun folderLabel(tree: Uri): String {
        val parts = DocumentsContract.getTreeDocumentId(tree).split(":", limit = 2)
        val path = parts.getOrNull(1).orEmpty()
        return when {
            parts[0] == "primary" -> if (path.isEmpty()) "Internal storage" else path
            path.isEmpty() -> "SD card"
            else -> "SD card/$path"
        }
    }
}
