package com.savevideos.save_videos

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import org.json.JSONObject
import java.io.File

/** Download settings the Flutter app saves in app_flutter/settings.json. */
data class DlPrefs(val wifiOnly: Boolean, val parallel: Int, val autoUpdate: Boolean = true)

object Prefs {
    fun load(ctx: Context): DlPrefs = try {
        val f = File(ctx.getDir("flutter", Context.MODE_PRIVATE), "settings.json")
        val j = if (f.exists()) JSONObject(f.readText()) else JSONObject()
        DlPrefs(
            wifiOnly = j.optBoolean("wifiOnly", false),
            parallel = j.optInt("parallel", 2).coerceIn(1, 3),
            autoUpdate = j.optBoolean("autoUpdate", true),
        )
    } catch (e: Exception) {
        DlPrefs(false, 2)
    }

    /** Wi-Fi, Ethernet, or any network Android says isn't metered. */
    fun onUnmeteredNetwork(ctx: Context): Boolean {
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val caps = cm.getNetworkCapabilities(cm.activeNetwork ?: return false) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ||
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
    }
}
