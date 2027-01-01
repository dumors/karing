package com.dumors.easylink.vpn_service

/** Mirrors the Dart FlutterVpnServiceState names. */
enum class VpnState(val dartName: String) {
    CONNECTED("connected"),
    CONNECTING("connecting"),
    DISCONNECTED("disconnected"),
    DISCONNECTING("disconnecting"),
    REASSERTING("reasserting"),
    INVALID("invalid"),
}
