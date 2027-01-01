/// VPN service lifecycle states, mirroring the names existing UI code
/// switches on. [invalid] means "native side not available / unknown" —
/// it must never be treated as connected.
enum FlutterVpnServiceState {
  connected,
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
