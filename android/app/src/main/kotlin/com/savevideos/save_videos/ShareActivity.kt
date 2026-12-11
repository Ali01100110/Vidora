package com.savevideos.save_videos

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs
import io.flutter.embedding.engine.FlutterEngine

/**
 * Opened from another app's Share menu. Transparent, so the Flutter popup
 * (the `shareMain` entry point in main.dart) floats over the app you were in.
 */
class ShareActivity : FlutterActivity() {
    private var handler: NativeHandler? = null

    override fun getDartEntrypointFunctionName(): String = "shareMain"

    override fun getBackgroundMode(): FlutterActivityLaunchConfigs.BackgroundMode =
        FlutterActivityLaunchConfigs.BackgroundMode.transparent

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        handler = NativeHandler(this, flutterEngine.dartExecutor.binaryMessenger).apply {
            pendingShared = NativeHandler.sharedTextOf(intent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handler?.onShared(NativeHandler.sharedTextOf(intent))
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        handler?.onPermissionsResult(requestCode)
    }

    override fun onDestroy() {
        handler?.dispose()
        handler = null
        super.onDestroy()
    }
}
