package com.dumors.easylink.vpn_service

import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.system.ErrnoException
import android.system.OsConstants
import io.nekohasekai.libbox.ExchangeContext
import io.nekohasekai.libbox.LocalDNSTransport
import java.net.InetAddress
import java.net.UnknownHostException
import java.util.concurrent.Executors

/**
 * Local (direct) DNS for the core, using the underlying physical network
 * so resolution never loops into the TUN. Non-raw mode: the core asks
 * for A/AAAA lookups by name (official libbox LocalDNSTransport).
 */
class LocalResolver(
    private val connectivity: ConnectivityManager,
    private val underlyingNetwork: () -> Network?,
) : LocalDNSTransport {
    private val executor = Executors.newCachedThreadPool { runnable ->
        Thread(runnable, "easylink-local-dns").apply { isDaemon = true }
    }

    override fun raw(): Boolean = false

    override fun lookup(ctx: ExchangeContext, network: String, domain: String) {
        executor.execute {
            try {
                val name = domain.trimEnd('.')
                val addresses: Array<InetAddress> = resolve(name)
                val filtered = addresses.filter { address ->
                    when (network) {
                        "ip4" -> address.address.size == 4
                        "ip6" -> address.address.size == 16
                        else -> true
                    }
                }
                if (filtered.isEmpty()) {
                    ctx.errorCode(3) // NXDOMAIN-ish: no records of asked type
                } else {
                    ctx.success(filtered.joinToString("\n") { it.hostAddress ?: "" })
                }
            } catch (e: UnknownHostException) {
                ctx.errorCode(3)
            } catch (e: ErrnoException) {
                ctx.errnoCode(e.errno)
            } catch (e: Exception) {
                ctx.errnoCode(OsConstants.EIO)
            }
        }
    }

    override fun exchange(ctx: ExchangeContext, message: ByteArray) {
        // raw() == false, the core never calls this.
        ctx.errnoCode(OsConstants.ENOSYS)
    }

    private fun resolve(name: String): Array<InetAddress> {
        val network = underlyingNetwork()
        if (network != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                return network.getAllByName(name)
            } catch (_: UnknownHostException) {
                // Fall through to the system resolver below.
            }
        }
        return InetAddress.getAllByName(name)
    }
}
