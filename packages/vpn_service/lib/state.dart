/// VPN service lifecycle states, mirroring the names existing UI code
/// switches on. [invalid] means "native side not available / unknown" —
/// it must never be treated as connected.
enum FlutterVpnServiceState {
  connected,

  /// Core/TUN is running but post-connect real-site validation did
  /// NOT pass. Traffic is being routed, yet no candidate proved it
  /// can open a real site — the UI must show this distinctly (amber,
  /// "未验证通过"), never as plain connected/green.
  connectedUnverified,
  connecting,
  disconnected,
  disconnecting,
  reasserting,
  invalid,
}

FlutterVpnServiceState flutterVpnServiceStateFromName(String? name) {
  for (final state in FlutterVpnServiceState.values) {
    if (state.name == name) return state;
  }
  return FlutterVpnServiceState.invalid;
}
