package com.dumors.easylink.vpn_service

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.IpPrefix
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.system.OsConstants
import androidx.core.app.NotificationCompat
import io.nekohasekai.libbox.BridgeOptions
import io.nekohasekai.libbox.BridgeSession
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.CommandServerHandler
import io.nekohasekai.libbox.ConnectionOwner
import io.nekohasekai.libbox.InterfaceUpdateListener
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.LocalDNSTransport
import io.nekohasekai.libbox.NeighborUpdateListener
import io.nekohasekai.libbox.NetworkInterfaceIterator
import io.nekohasekai.libbox.Notification as LibboxNotification
import io.nekohasekai.libbox.OverrideOptions
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.PlatformUser
import io.nekohasekai.libbox.SetupOptions
import io.nekohasekai.libbox.ShellSession
import io.nekohasekai.libbox.StringIterator
import io.nekohasekai.libbox.SystemProxyStatus
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.WIFIState
import java.io.File
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.NetworkInterface
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference

/**
 * Android VPN service running the official sing-box core via libbox.
 *
 * Written from scratch against the official sing-box v1.14.13 libbox
 * API (experimental/libbox): Libbox.setup -> Libbox.newCommandServer
 * (CommandServerHandler + PlatformInterface) -> startOrReloadService.
 *
 * Honesty rules: state only becomes CONNECTED after the core accepted
 * the config AND (in TUN mode) openTun established the interface.
 * Every failure path broadcasts/reports the real error and returns to
 * DISCONNECTED; nothing here reports a fake connection.
 */
class VpnServiceImpl : VpnService(), PlatformInterface, CommandServerHandler {

    companion object {
        const val ACTION_START = "com.dumors.easylink.vpn_service.ACTION_START"
        const val ACTION_STOP = "com.dumors.easylink.vpn_service.ACTION_STOP"
        const val ACTION_START_RESULT = "com.dumors.easylink.vpn_service.ACTION_START_RESULT"
        const val ACTION_STOPED = "com.dumors.easylink.vpn_service.ACTION_STOPED"
        const val ACTION_STATE = "com.dumors.easylink.vpn_service.ACTION_STATE"

        /** Marker/settings file in filesDir (tile + automation checks). */
        const val service_file_name = "easylink_service.json"

        const val EXTRA_CONFIG_PATH = "configPath"
        const val EXTRA_TUN_MODE = "tunMode"

        private const val NOTIFICATION_CHANNEL = "easylink_vpn"
        private const val NOTIFICATION_ID = 1

        private val stateRef = AtomicReference(VpnState.DISCONNECTED)
        private val lastErrorRef = AtomicReference<String?>(null)

        // Ring buffer of core log lines (writeDebugMessage). The
        // clash_api delay endpoint only returns a generic error, so
        // validation failures surface the core's own dial/DNS reason
        // from here instead of leaving the user with "unknown".
        private val coreLog = ArrayDeque<String>()
        private const val CORE_LOG_MAX = 2000

        internal fun appendCoreLog(message: String) {
            synchronized(coreLog) {
                for (line in message.lineSequence()) {
                    if (line.isBlank()) continue
                    coreLog.addLast(line)
                    while (coreLog.size > CORE_LOG_MAX) coreLog.removeFirst()
                }
            }
        }

        @JvmStatic
        fun getCoreLogTail(maxLines: Int): String = synchronized(coreLog) {
            coreLog.takeLast(maxLines.coerceIn(1, CORE_LOG_MAX))
                .joinToString("\n")
        }

        @JvmStatic
        fun getCurrentState(): VpnState = stateRef.get()

        @JvmStatic
        fun getLastError(): String? = lastErrorRef.get()

        internal fun setState(context: Context, state: VpnState, error: String? = null) {
            stateRef.set(state)
            if (error != null) lastErrorRef.set(error)
            if (state == VpnState.CONNECTED) lastErrorRef.set(null)
            VpnServicePlugin.notifyState(state, error)
            val intent = Intent(ACTION_STATE).setPackage(context.packageName)
            intent.putExtra("state", state.dartName)
            error?.let { intent.putExtra("error", it) }
            context.sendBroadcast(intent)
        }
    }

    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "easylink-vpn").apply { isDaemon = true }
    }

    private var commandServer: CommandServer? = null
    private var tunFd: ParcelFileDescriptor? = null
    private var networkMonitor: DefaultNetworkMonitor? = null
    private var localResolver: LocalResolver? = null
    private var setupDone = false
    private var currentConfigPath: String? = null
    private var tunMode: Boolean = true

    override fun onCreate() {
        super.onCreate()
        networkMonitor = DefaultNetworkMonitor(this)
        val connectivity =
            getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        localResolver = LocalResolver(connectivity) { networkMonitor?.defaultNetwork }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                val configPath = intent.getStringExtra(EXTRA_CONFIG_PATH)
                    ?: savedConfigPath()
                tunMode = intent.getBooleanExtra(EXTRA_TUN_MODE, true)
                if (configPath.isNullOrEmpty()) {
                    failStart("no core config path (start EasyLink from the app once)")
                    return START_NOT_STICKY
                }
                startForegroundNotification()
                executor.execute { startCore(configPath) }
            }
            ACTION_STOP -> executor.execute { stopCore() }
            else -> {
                // Always-on VPN / system restart: only start if we have a
                // saved config, otherwise stop cleanly instead of faking.
                val configPath = savedConfigPath()
                if (!configPath.isNullOrEmpty() && stateRef.get() != VpnState.CONNECTED) {
                    startForegroundNotification()
                    executor.execute { startCore(configPath) }
                } else if (stateRef.get() != VpnState.CONNECTED) {
                    stopSelf()
                }
            }
        }
        return START_STICKY
    }

    override fun onRevoke() {
        executor.execute { stopCore() }
        super.onRevoke()
    }

    override fun onDestroy() {
        executor.execute { stopCore() }
        super.onDestroy()
    }

    private fun savedConfigPath(): String? {
        return try {
            val file = File(filesDir, service_file_name)
            if (!file.exists()) return null
            val json = org.json.JSONObject(file.readText())
            tunMode = json.optBoolean("tun_mode", true)
            json.optString("config_path").ifEmpty { null }
        } catch (_: Exception) {
            null
        }
    }

    private fun saveServiceFile(configPath: String) {
        try {
            val json = org.json.JSONObject()
            json.put("config_path", configPath)
            json.put("tun_mode", tunMode)
            File(filesDir, service_file_name).writeText(json.toString())
        } catch (_: Exception) {
        }
    }

    private fun failStart(message: String) {
        setState(this, VpnState.DISCONNECTED, message)
        sendBroadcast(
            Intent(ACTION_START_RESULT).setPackage(packageName)
                .putExtra("success", false).putExtra("error", message),
        )
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun startCore(configPath: String) {
        appendCoreLog("=== EasyLink core start ${java.util.Date()} ===")
        setState(this, VpnState.CONNECTING)
        try {
            val configContent = File(configPath).readText()
            // Fail fast on a config the official core rejects, with its
            // own error text, before touching the TUN.
            Libbox.checkConfig(configContent)
            ensureSetup()
            val server = commandServer ?: Libbox.newCommandServer(this, this).also {
                it.start()
                commandServer = it
            }
            val options = OverrideOptions()
            server.startOrReloadService(configContent, options)
            currentConfigPath = configPath
            saveServiceFile(configPath)
            setState(this, VpnState.CONNECTED)
            sendBroadcast(
                Intent(ACTION_START_RESULT).setPackage(packageName)
                    .putExtra("success", true),
            )
        } catch (e: Exception) {
            failStart(e.message ?: e.toString())
        }
    }

    private fun stopCore() {
        setState(this, VpnState.DISCONNECTING)
        try {
            commandServer?.closeService()
        } catch (_: Exception) {
        }
        try {
            commandServer?.close()
        } catch (_: Exception) {
        }
        commandServer = null
        networkMonitor?.stop()
        try {
            tunFd?.close()
        } catch (_: Exception) {
        }
        tunFd = null
        setState(this, VpnState.DISCONNECTED)
        sendBroadcast(Intent(ACTION_STOPED).setPackage(packageName))
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun ensureSetup() {
        if (setupDone) return
        val options = SetupOptions()
        options.basePath = filesDir.absolutePath
        options.workingPath = File(filesDir, "working").absolutePath
        options.tempPath = cacheDir.absolutePath
        options.fixAndroidStack = true
        options.logMaxLines = 3000
        options.debug = false
        options.crashReportSource = "EasyLink"
        options.appVersion = appVersion()
        options.appMarketingVersion = appVersion()
        Libbox.setup(options)
        setupDone = true
    }

    private fun appVersion(): String = try {
        packageManager.getPackageInfo(packageName, 0).versionName ?: ""
    } catch (_: Exception) {
        ""
    }

    private fun startForegroundNotification() {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    NOTIFICATION_CHANNEL,
                    "EasyLink VPN",
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
        }
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val pendingIntent = launchIntent?.let {
            PendingIntent.getActivity(
                this, 0, it,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }
        val notification: Notification = NotificationCompat.Builder(this, NOTIFICATION_CHANNEL)
            .setContentTitle("EasyLink")
            .setContentText("VPN is running")
            .setSmallIcon(android.R.drawable.stat_sys_warning)
            .setContentIntent(pendingIntent)
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    // ---- CommandServerHandler ----

    override fun serviceStop() {
        executor.execute { stopCore() }
    }

    override fun serviceReload() {
        val configPath = currentConfigPath ?: savedConfigPath()
            ?: throw Exception("no config to reload")
        executor.execute { startCore(configPath) }
    }

    override fun getSystemProxyStatus(): SystemProxyStatus {
        val status = SystemProxyStatus()
        status.available = false
        status.enabled = false
        return status
    }

    override fun setSystemProxyEnabled(enabled: Boolean) {
        throw Exception("system proxy is not available on Android; use TUN mode")
    }

    override fun triggerNativeCrash() {
        throw Exception("native crash trigger is disabled in EasyLink")
    }

    override fun writeDebugMessage(message: String) {
        android.util.Log.d("EasyLinkCore", message)
        appendCoreLog(message)
    }

    override fun connectSSHAgent(): Int =
        throw Exception("SSH agent is not available on Android")

    // ---- PlatformInterface ----

    override fun localDNSTransport(): LocalDNSTransport = localResolver!!

    override fun usePlatformAutoDetectInterfaceControl(): Boolean = true

    override fun autoDetectInterfaceControl(fd: Int) {
        if (!protect(fd)) throw Exception("VpnService.protect($fd) failed")
    }

    override fun openTun(options: TunOptions): Int {
        if (!tunMode) {
            throw Exception("core asked for TUN but EasyLink is in proxy-only mode")
        }
        val builder = Builder()
        builder.setSession("EasyLink")
        builder.setMtu(options.getMTU())
        builder.setBlocking(false)
        for ((address, prefix) in options.getInet4Address().toPrefixList()) {
            builder.addAddress(address, prefix)
        }
        for ((address, prefix) in options.getInet6Address().toPrefixList()) {
            builder.addAddress(address, prefix)
        }
        if (options.getAutoRoute()) {
            val v4Routes = options.getInet4RouteAddress().toPrefixList()
                .ifEmpty { options.getInet4RouteRange().toPrefixList() }
            val v6Routes = options.getInet6RouteAddress().toPrefixList()
                .ifEmpty { options.getInet6RouteRange().toPrefixList() }
            if (v4Routes.isEmpty() && v6Routes.isEmpty()) {
                builder.addRoute("0.0.0.0", 0)
                builder.addRoute("::", 0)
            } else {
                for ((address, prefix) in v4Routes + v6Routes) {
                    builder.addRoute(address, prefix)
                }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                for ((address, prefix) in
                options.getInet4RouteExcludeAddress().toPrefixList() +
                    options.getInet6RouteExcludeAddress().toPrefixList()) {
                    builder.excludeRoute(IpPrefix(java.net.InetAddress.getByName(address), prefix))
                }
            }
        }
        val dnsServers = try {
            options.getDNSServerAddress().toList()
        } catch (_: Exception) {
            emptyList()
        }
        for (dns in dnsServers) {
            try {
                builder.addDnsServer(dns)
            } catch (_: Exception) {
            }
        }
        val includePackages = options.getIncludePackage().toList()
        val excludePackages = options.getExcludePackage().toList()
        if (includePackages.isNotEmpty()) {
            for (pkg in includePackages) {
                try {
                    builder.addAllowedApplication(pkg)
                } catch (_: PackageManager.NameNotFoundException) {
                }
            }
        } else {
            // Never route our own traffic into the TUN (protect() is the
            // second line of defence for core sockets).
            try {
                builder.addDisallowedApplication(packageName)
            } catch (_: PackageManager.NameNotFoundException) {
            }
            for (pkg in excludePackages) {
                try {
                    builder.addDisallowedApplication(pkg)
                } catch (_: PackageManager.NameNotFoundException) {
                }
            }
        }
        if (options.isHTTPProxyEnabled() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                builder.setHttpProxy(
                    android.net.ProxyInfo.buildDirectProxy(
                        options.getHTTPProxyServer(),
                        options.getHTTPProxyServerPort(),
                        options.getHTTPProxyBypassDomain().toList(),
                    ),
                )
            } catch (_: Exception) {
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            builder.setMetered(false)
        }
        val fd = builder.establish()
            ?: throw Exception(
                "VpnService.Builder.establish() returned null " +
                    "(VPN permission not granted or another VPN is active)",
            )
        tunFd?.close()
        tunFd = fd
        return fd.fd
    }

    override fun findConnectionOwner(
        ipProtocol: Int,
        sourceAddress: String,
        sourcePort: Int,
        destinationAddress: String,
        destinationPort: Int,
    ): ConnectionOwner {
        throw Exception("connection owner lookup is not implemented on Android")
    }

    override fun startDefaultInterfaceMonitor(listener: InterfaceUpdateListener) {
        networkMonitor?.start(listener)
    }

    override fun closeDefaultInterfaceMonitor(listener: InterfaceUpdateListener) {
        networkMonitor?.stop()
    }

    override fun getInterfaces(): NetworkInterfaceIterator {
        val monitor = networkMonitor
        val result = mutableListOf<io.nekohasekai.libbox.NetworkInterface>()
        val networks = monitor?.allNetworks() ?: emptyArray()
        for (network in networks) {
            val linkProperties = monitor?.linkProperties(network) ?: continue
            val name = linkProperties.interfaceName ?: continue
            val javaInterface = try {
                NetworkInterface.getByName(name)
            } catch (_: Exception) {
                null
            } ?: continue
            val item = io.nekohasekai.libbox.NetworkInterface()
            item.index = javaInterface.index
            item.mtu = try {
                javaInterface.mtu
            } catch (_: Exception) {
                0
            }
            item.name = name
            item.addresses = StringListIterator(
                linkProperties.linkAddresses.map { "${it.address.hostAddress}/${it.prefixLength}" },
            )
            item.flags = interfaceFlags(javaInterface)
            val caps = monitor.capabilities(network)
            item.type = when {
                caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true ->
                    Libbox.InterfaceTypeWIFI
                caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true ->
                    Libbox.InterfaceTypeCellular
                caps?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true ->
                    Libbox.InterfaceTypeEthernet
                else -> Libbox.InterfaceTypeOther
            }
            item.dnsServer = StringListIterator(
                linkProperties.dnsServers.mapNotNull { it.hostAddress },
            )
            item.gateway = StringListIterator(
                linkProperties.routes.mapNotNull { route ->
                    route.gateway?.hostAddress?.takeIf { route.isDefaultRoute }
                },
            )
            item.metered = caps?.hasCapability(
                NetworkCapabilities.NET_CAPABILITY_NOT_METERED,
            ) != true
            result.add(item)
        }
        // Address sanity: keep only interfaces with a usable address.
        val usable = result.filter { it.addresses.hasNext() }
        return NetworkInterfaceListIterator(usable)
    }

    private fun interfaceFlags(iface: NetworkInterface): Int {
        var flags = 0
        try {
            if (iface.isUp) flags = flags or OsConstants.IFF_UP
            if (iface.isLoopback) flags = flags or OsConstants.IFF_LOOPBACK
            if (iface.isPointToPoint) flags = flags or OsConstants.IFF_POINTOPOINT
            if (iface.supportsMulticast()) flags = flags or OsConstants.IFF_MULTICAST
            if (iface.interfaceAddresses.any { it.address is Inet4Address }) {
                flags = flags or OsConstants.IFF_BROADCAST
            }
            if (iface.interfaceAddresses.any { it.address is Inet6Address }) {
                flags = flags or OsConstants.IFF_RUNNING
            }
        } catch (_: Exception) {
        }
        return flags
    }

    override fun underNetworkExtension(): Boolean = false
    override fun underAppStore(): Boolean = false
    override fun includeAllNetworks(): Boolean = false

    override fun readWIFIState(): WIFIState? = null

    override fun clearDNSCache() {}

    override fun sendNotification(notification: LibboxNotification) {
        throw Exception("core notifications are not shown on Android")
    }

    override fun cancelNotification(identifier: String, typeID: Int) {}

    override fun startNeighborMonitor(listener: NeighborUpdateListener) {
        throw Exception("neighbor monitor is not available on Android")
    }

    override fun closeNeighborMonitor(listener: NeighborUpdateListener) {}

    override fun registerMyInterface(name: String) {}

    override fun usePlatformShell(): Boolean = false

    override fun checkPlatformShell() {
        throw Exception("platform shell is not available on Android")
    }

    override fun openShellSession(
        user: PlatformUser,
        command: String,
        environ: StringIterator,
        term: String,
        rows: Int,
        cols: Int,
    ): ShellSession = throw Exception("platform shell is not available on Android")

    override fun lookupUser(username: String): PlatformUser =
        throw Exception("user lookup is not available on Android")

    override fun lookupSFTPServer(): String =
        throw Exception("SFTP server is not available on Android")

    override fun readSystemSSHHostKey(): String =
        throw Exception("SSH host key is not available on Android")

    override fun tailscaleHostname(): String = Build.MODEL ?: "easylink-android"

    override fun usePlatformBridge(): Boolean = false

    override fun createBridge(options: BridgeOptions): BridgeSession =
        throw Exception("platform bridge is not available on Android")
}
