package com.savevideos.save_videos

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/** The full app. All platform work lives in [NativeHandler]. */
class MainActivity : FlutterActivity() {
    private var handler: NativeHandler? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        handler = NativeHandler(this, flutterEngine.dartExecutor.binaryMessenger).apply {
            pendingShared = NativeHandler.sharedTextOf(intent)
            pendingTab = intent?.getStringExtra("tab")
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handler?.onShared(NativeHandler.sharedTextOf(intent))
        handler?.onOpenTab(intent.getStringExtra("tab"))
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        handler?.onActivityResult(requestCode, resultCode, data)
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
