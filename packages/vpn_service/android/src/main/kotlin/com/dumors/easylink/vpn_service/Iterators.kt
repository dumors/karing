package com.dumors.easylink.vpn_service

import io.nekohasekai.libbox.NetworkInterface
import io.nekohasekai.libbox.NetworkInterfaceIterator
import io.nekohasekai.libbox.StringIterator

/** gomobile iterator adapters (libbox StringIterator/NetworkInterfaceIterator). */
class StringListIterator(private val values: List<String>) : StringIterator {
    private var index = 0
    override fun len(): Int = values.size
    override fun hasNext(): Boolean = index < values.size
    override fun next(): String = if (hasNext()) values[index++] else ""
}

class NetworkInterfaceListIterator(
    private val values: List<NetworkInterface>,
) : NetworkInterfaceIterator {
    private var index = 0
    override fun hasNext(): Boolean = index < values.size
    override fun next(): NetworkInterface? = if (hasNext()) values[index++] else null
}

fun io.nekohasekai.libbox.StringIterator?.toList(): List<String> {
    if (this == null) return emptyList()
    val result = mutableListOf<String>()
    while (hasNext()) result.add(next())
    return result
}

fun io.nekohasekai.libbox.RoutePrefixIterator?.toPrefixList(): List<Pair<String, Int>> {
    if (this == null) return emptyList()
    val result = mutableListOf<Pair<String, Int>>()
    while (hasNext()) {
        val prefix = next() ?: continue
        result.add(prefix.address() to prefix.prefix())
    }
    return result
}
