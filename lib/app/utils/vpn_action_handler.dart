/// Bridge between out-of-UI triggers (deep links, tray menu, Android
/// broadcast / method channel) and the home screen, which owns the VPN
/// state machine. The home screen installs these callbacks; triggers
/// invoke them with a source tag (`scheme`, `menu`, ...) and whether
/// the action should run in the background.
class VpnActionHandler {
  VpnActionHandler._();

  static void Function(String from, bool background)? vpnConnect;
  static void Function(String from, bool background)? vpnDisconnect;
  static void Function(String from, bool background)? vpnReconnect;
}
