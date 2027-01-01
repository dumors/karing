package com.dumors.easylink.vpn_service

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import io.nekohasekai.libbox.InterfaceUpdateListener
import java.net.NetworkInterface

/**
 * Tracks the default physical network (never our own TUN) and reports
 * changes to the core, which rebinds outbounds. Also the source for
 * getInterfaces()/underlying-network DNS.
 */
class DefaultNetworkMonitor(context: Context) {
    private val connectivity =
        context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    @Volatile
    var defaultNetwork: Network? = null
        private set

    @Volatile
    private var listener: InterfaceUpdateListener? = null

    private var callback: ConnectivityManager.NetworkCallback? = null

    fun start(listener: InterfaceUpdateListener) {
        this.listener = listener
        if (callback != null) {
            notifyCurrent()
            return
        }
        val request = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            .build()
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                defaultNetwork = network
                notifyCurrent()
            }

            override fun onLost(network: Network) {
                if (defaultNetwork == network) {
                    defaultNetwork = connectivity.activeNetwork?.takeIf { isPhysical(it) }
                    notifyCurrent()
                }
            }

            override fun onCapabilitiesChanged(
                network: Network,
                capabilities: NetworkCapabilities,
            ) {
                if (defaultNetwork == network) notifyCurrent()
            }

            override fun onLinkPropertiesChanged(
                network: Network,
                linkProperties: LinkProperties,
            ) {
                if (defaultNetwork == network) notifyCurrent()
            }
        }
        callback = cb
        try {
            connectivity.registerNetworkCallback(request, cb)
        } catch (_: Exception) {
            // Still report the current network below.
        }
        defaultNetwork = connectivity.activeNetwork?.takeIf { isPhysical(it) }
        notifyCurrent()
    }

    fun stop() {
        callback?.let {
            try {
                connectivity.unregisterNetworkCallback(it)
            } catch (_: Exception) {
            }
        }
        callback = null
        listener = null
    }

    private fun isPhysical(network: Network): Boolean {
        val caps = connectivity.getNetworkCapabilities(network) ?: return false
        return !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
    }

    private fun notifyCurrent() {
        val updateListener = listener ?: return
        val network = defaultNetwork
        if (network == null) {
            updateListener.updateDefaultInterface("", -1, false, false)
            return
        }
        val linkProperties = connectivity.getLinkProperties(network)
        val interfaceName = linkProperties?.interfaceName ?: ""
        val index = try {
            NetworkInterface.getByName(interfaceName)?.index ?: -1
        } catch (_: Exception) {
            -1
        }
        val caps = connectivity.getNetworkCapabilities(network)
        val metered = caps?.hasCapability(
            NetworkCapabilities.NET_CAPABILITY_NOT_METERED,
        ) != true
        val constrained = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            caps?.hasCapability(
                NetworkCapabilities.NET_CAPABILITY_NOT_CONGESTED,
            ) != true
        } else {
            false
        }
        updateListener.updateDefaultInterface(interfaceName, index, metered, constrained)
    }

    fun linkProperties(network: Network): LinkProperties? =
        connectivity.getLinkProperties(network)

    fun capabilities(network: Network): NetworkCapabilities? =
        connectivity.getNetworkCapabilities(network)

    fun allNetworks(): Array<Network> = connectivity.allNetworks
}
