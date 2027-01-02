// Dart API for the local vpn_service platform package.
//
// Stage 2 skeleton only: every method goes through the platform channel
// and, until the native side (Android Kotlin VpnService + libbox, Windows
// service process) lands, fails explicitly. Nothing here reports a fake
// "connected" state or pretends an action succeeded.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:vpn_service/state.dart';

export 'package:vpn_service/state.dart';

class FlutterVpnServiceError {
  FlutterVpnServiceError(this.message);
  String message;

  @override
  String toString() => message;
}

class FlutterVpnService {
  static const MethodChannel _channel = MethodChannel('vpn_service');
  static const EventChannel _stateChannel = EventChannel('vpn_service/state');

  static const String notImplementedMessage =
      'vpn_service native implementation is not ready yet (stage 2: '
      'Android VpnService + official sing-box libbox / Windows service). '
      'The VPN was NOT started.';

  static Future<FlutterVpnServiceError?> _invokeError(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    try {
      final result = await _channel.invokeMethod<dynamic>(method, arguments);
      if (result is String && result.isNotEmpty) {
        return FlutterVpnServiceError(result);
      }
      return null;
    } on MissingPluginException {
      return FlutterVpnServiceError(notImplementedMessage);
    } on PlatformException catch (e) {
      return FlutterVpnServiceError(e.message ?? e.code);
    }
  }

  /// Start the native VPN/core with the sing-box config at [configPath].
  static Future<FlutterVpnServiceError?> start({
    required String configPath,
    required bool tunMode,
    required Duration timeout,
  }) {
    return _invokeError('start', {
      'configPath': configPath,
      'tunMode': tunMode,
      'timeoutMs': timeout.inMilliseconds,
    });
  }

  static Future<FlutterVpnServiceError?> stop() => _invokeError('stop');

  static Future<FlutterVpnServiceError?> reload({
    required String configPath,
    required bool tunMode,
    required Duration timeout,
  }) {
    return _invokeError('reload', {
      'configPath': configPath,
      'tunMode': tunMode,
      'timeoutMs': timeout.inMilliseconds,
    });
  }

  static Future<FlutterVpnServiceState> getState() async {
    try {
      final name = await _channel.invokeMethod<String>('getState');
      return flutterVpnServiceStateFromName(name);
    } on MissingPluginException {
      return FlutterVpnServiceState.invalid;
    } on PlatformException {
      return FlutterVpnServiceState.invalid;
    }
  }

  static Stream<FlutterVpnServiceState> get onStateChanged {
    return _stateChannel.receiveBroadcastStream().map(
      (event) => flutterVpnServiceStateFromName(event?.toString()),
    );
  }

  /// Android: SDK level as a string (callers int.tryParse it). Derived
  /// from the real platform version when the native side is absent.
  static Future<String> getSystemVersion() async {
    try {
      final version = await _channel.invokeMethod<String>('getSystemVersion');
      if (version != null && version.isNotEmpty) return version;
    } on MissingPluginException {
      // fall through to Dart platform info
    } on PlatformException {
      // fall through
    }
    if (Platform.isAndroid) {
      final match = RegExp(
        r'API\s*(\d+)',
      ).firstMatch(Platform.operatingSystemVersion);
      if (match != null) return match.group(1)!;
    }
    return Platform.operatingSystemVersion;
  }

  static Future<Directory?> getAppGroupDirectory(String groupId) async {
    try {
      final path = await _channel.invokeMethod<String>('getAppGroupDirectory', {
        'groupId': groupId,
      });
      return path == null ? null : Directory(path);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> isServiceAuthorized(String servicePath) async {
    try {
      return await _channel.invokeMethod<bool>('isServiceAuthorized', {
            'servicePath': servicePath,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<FlutterVpnServiceError?> authorizeService(
    String servicePath,
    String password,
  ) {
    return _invokeError('authorizeService', {
      'servicePath': servicePath,
      'password': password,
    });
  }

  static Future<FlutterVpnServiceError?> firewallAddPorts(
    List<int> ports,
    String exeName,
  ) {
    return _invokeError('firewallAddPorts', {
      'ports': ports,
      'exeName': exeName,
    });
  }

  static Future<FlutterVpnServiceError?> setAlwaysOn(bool value) {
    return _invokeError('setAlwaysOn', {'value': value});
  }

  /// Returns an error string, or null on success (existing call sites
  /// show the string directly).
  static Future<String?> setExcludeFromRecents(bool value) async {
    final error = await _invokeError('setExcludeFromRecents', {'value': value});
    return error?.message;
  }

  static Future<FlutterVpnServiceError?> hideDockIcon(bool hide) {
    return _invokeError('hideDockIcon', {'hide': hide});
  }

  /// Last [maxLines] core log lines captured by the native side
  /// (dial/DNS errors included), or '' when unavailable. Used to put
  /// the core's own reason into validation-failure messages instead
  /// of clash_api's generic "An error occurred in the delay test".
  static Future<String> getCoreLogTail({int maxLines = 40}) async {
    try {
      return await _channel.invokeMethod<String>('getCoreLogTail', {
            'maxLines': maxLines,
          }) ??
          '';
    } on MissingPluginException {
      return '';
    } on PlatformException {
      return '';
    }
  }

  /// DEPRECATED: home statistics no longer come through the native
  /// channel (this stub only ever returned "", which the UI parsed
  /// as all-zero stats). Use ClashApi.getConnectionsStats against
  /// the official clash_api /connections endpoint instead. Kept
  /// only for method-channel compatibility; do not add callers.
  static Future<String> clashiApiConnections(bool onlyActive) async {
    try {
      return await _channel.invokeMethod<String>('clashiApiConnections', {
            'onlyActive': onlyActive,
          }) ??
          '';
    } on MissingPluginException {
      return '';
    } on PlatformException {
      return '';
    }
  }
}
