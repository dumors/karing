// System-proxy control (Windows/macOS/Linux).
//
// Stage 2 skeleton: channel-backed, explicit errors until the native
// implementation lands. [isEnabled] returns false when unknown rather
// than claiming the system proxy is set.
import 'package:flutter/services.dart';

class ProxyManager {
  static const MethodChannel _channel = MethodChannel(
    'vpn_service/proxy_manager',
  );

  static const String notImplementedMessage =
      'system proxy control is not implemented yet in the local '
      'vpn_service package (stage 2); the system proxy was NOT changed.';

  /// Enable/disable the OS system proxy pointing at host:port.
  /// Returns an error message, or null on success.
  static Future<String?> setSystemProxy(
    bool enable, {
    String host = '127.0.0.1',
    int port = 0,
    List<String> bypassDomains = const [],
  }) async {
    try {
      final result = await _channel.invokeMethod<dynamic>('setSystemProxy', {
        'enable': enable,
        'host': host,
        'port': port,
        'bypassDomains': bypassDomains,
      });
      return result is String && result.isNotEmpty ? result : null;
    } on MissingPluginException {
      return notImplementedMessage;
    } on PlatformException catch (e) {
      return e.message ?? e.code;
    }
  }

  static Future<bool> isEnabled() async {
    try {
      return await _channel.invokeMethod<bool>('isSystemProxyEnabled') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
