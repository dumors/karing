package com.dumors.easylink.vpn_service

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import java.io.File

/**
 * Restarts EasyLink after boot only when a previous session saved a
 * config and the user enabled auto-start in that saved file. Otherwise
 * it does nothing; it never invents a connection.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            return
        }
        val file = File(context.filesDir, VpnServiceImpl.service_file_name)
        if (!file.exists()) return
        val json = try {
            org.json.JSONObject(file.readText())
        } catch (_: Exception) {
            return
        }
        if (!json.optBoolean("auto_start", false)) return
        val configPath = json.optString("config_path")
        if (configPath.isEmpty() || !File(configPath).exists()) return
        val serviceIntent = Intent(context, VpnServiceImpl::class.java)
        serviceIntent.action = VpnServiceImpl.ACTION_START
        serviceIntent.putExtra(VpnServiceImpl.EXTRA_CONFIG_PATH, configPath)
        serviceIntent.putExtra(
            VpnServiceImpl.EXTRA_TUN_MODE,
            json.optBoolean("tun_mode", true),
        )
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(serviceIntent)
            } else {
                context.startService(serviceIntent)
            }
        } catch (_: Exception) {
            // Background start restrictions: the user can start manually.
        }
    }
}
