package com.dumors.easylink.vpn_service

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.File

/**
 * Flutter bridge for the Dart `vpn_service` package.
 *
 * start/stop/reload drive VpnServiceImpl and only report success after
 * the service broadcasts its real result (core accepted the config and,
 * in TUN mode, the interface is up). Errors are returned as strings,
 * matching the Dart API contract; nothing fakes a connected state.
 */
class VpnServicePlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler,
    ActivityAware,
    PluginRegistry.ActivityResultListener {

    companion object {
        private const val REQUEST_VPN_PERMISSION = 0xEA51
        private var eventSink: EventChannel.EventSink? = null
        private val mainHandler = Handler(Looper.getMainLooper())

        internal fun notifyState(state: VpnState, error: String?) {
            mainHandler.post { eventSink?.success(state.dartName) }
        }
    }

    private lateinit var context: Context
    private var activity: Activity? = null
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingStart: Triple<String, Boolean, MethodChannel.Result>? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methodChannel = MethodChannel(binding.binaryMessenger, "vpn_service")
        methodChannel?.setMethodCallHandler(this)
        eventChannel = EventChannel(binding.binaryMessenger, "vpn_service/state")
        eventChannel?.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
        methodChannel = null
        eventChannel = null
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        events?.success(VpnServiceImpl.getCurrentState().dartName)
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_VPN_PERMISSION) return false
        val start = pendingStart
        pendingStart = null
        pendingPermissionResult = null
        if (resultCode == Activity.RESULT_OK && start != null) {
            launchService(start.first, start.second, start.third)
        } else {
            start?.third?.success(
                "VPN permission was not granted; EasyLink was NOT started.",
            )
        }
        return true
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start", "reload" -> {
                val configPath = call.argument<String>("configPath")
                val tunMode = call.argument<Boolean>("tunMode") ?: true
                if (configPath.isNullOrEmpty()) {
                    result.success("missing configPath; EasyLink was NOT started.")
                    return
                }
                if (!File(configPath).exists()) {
                    result.success("core config not found: $configPath")
                    return
                }
                if (tunMode) {
                    val prepareIntent = VpnService.prepare(context)
                    if (prepareIntent != null) {
                        val currentActivity = activity
                        if (currentActivity == null) {
                            result.success(
                                "VPN permission is required but no activity is " +
                                    "available to ask; EasyLink was NOT started.",
                            )
                            return
                        }
                        pendingStart = Triple(configPath, tunMode, result)
                        @Suppress("DEPRECATION")
                        currentActivity.startActivityForResult(
                            prepareIntent,
                            REQUEST_VPN_PERMISSION,
                        )
                        return
                    }
                }
                launchService(configPath, tunMode, result)
            }
            "stop" -> {
                val intent = Intent(context, VpnServiceImpl::class.java)
                intent.action = VpnServiceImpl.ACTION_STOP
                try {
                    context.startService(intent)
                    result.success(null)
                } catch (e: Exception) {
                    result.success(e.message ?: e.toString())
                }
            }
            "getState" -> result.success(VpnServiceImpl.getCurrentState().dartName)
            // MASQUE engine (libusque.so) is exec'd from here;
            // Android 10+ forbids exec from the data directory.
            "getNativeLibraryDir" ->
                result.success(context.applicationInfo.nativeLibraryDir)
            "getSystemVersion" -> result.success(Build.VERSION.SDK_INT.toString())
            "getAppGroupDirectory" -> result.success(context.filesDir.absolutePath)
            "isServiceAuthorized" -> result.success(true)
            "authorizeService", "firewallAddPorts", "hideDockIcon" ->
                result.success(
                    "${call.method} is a desktop operation and is not " +
                        "available on Android.",
                )
            "setAlwaysOn" -> result.success(
                "always-on VPN is controlled in Android system settings " +
                    "(Settings > Network > VPN > EasyLink > Always-on VPN).",
            )
            "setExcludeFromRecents" -> result.success(null)
            // Deprecated stub, kept for channel compatibility only.
            // Statistics are fetched in Dart via the official
            // clash_api /connections endpoint (ClashApi
            // .getConnectionsStats); do not reimplement HTTP here.
            "clashiApiConnections" -> result.success("")
            "getCoreLogTail" -> result.success(
                VpnServiceImpl.getCoreLogTail(
                    call.argument<Int>("maxLines") ?: 40,
                ),
            )
            else -> result.notImplemented()
        }
    }

    private fun launchService(
        configPath: String,
        tunMode: Boolean,
        result: MethodChannel.Result,
    ) {
        // Wait for the service's real result broadcast so Dart only sees
        // success when the core actually started.
        val receiver = object : android.content.BroadcastReceiver() {
            override fun onReceive(ctx: Context, intent: Intent) {
                try {
                    context.unregisterReceiver(this)
                } catch (_: Exception) {
                }
                if (intent.getBooleanExtra("success", false)) {
                    result.success(null)
                } else {
                    result.success(
                        intent.getStringExtra("error")
                            ?: "EasyLink core failed to start (no detail).",
                    )
                }
            }
        }
        val filter = android.content.IntentFilter(VpnServiceImpl.ACTION_START_RESULT)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(receiver, filter)
        }
        val intent = Intent(context, VpnServiceImpl::class.java)
        intent.action = VpnServiceImpl.ACTION_START
        intent.putExtra(VpnServiceImpl.EXTRA_CONFIG_PATH, configPath)
        intent.putExtra(VpnServiceImpl.EXTRA_TUN_MODE, tunMode)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        } catch (e: Exception) {
            try {
                context.unregisterReceiver(receiver)
            } catch (_: Exception) {
            }
            result.success(e.message ?: e.toString())
        }
    }
}
