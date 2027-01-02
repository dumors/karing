// Dart API for the local vpn_service platform package.
//
// Android: platform channel to the Kotlin VpnService + libbox.
// Desktop (Windows/Linux/macOS): the official sing-box binary runs
// as a child process (desktop_core.dart), system-proxy mode first.
// Nothing here reports a fake "connected" state.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:vpn_service/desktop_core.dart';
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
      'vpn_service is not implemented on this platform. '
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
  }) async {
    if (DesktopCore.isDesktop) {
      final error = await DesktopCore.start(
        configPath: configPath,
        tunMode: tunMode,
        timeout: timeout,
      );
      return error == null ? null : FlutterVpnServiceError(error);
    }
    return _invokeError('start', {
      'configPath': configPath,
      'tunMode': tunMode,
      'timeoutMs': timeout.inMilliseconds,
    });
  }

  static Future<FlutterVpnServiceError?> stop() async {
    if (DesktopCore.isDesktop) {
      final error = await DesktopCore.stop();
      return error == null ? null : FlutterVpnServiceError(error);
    }
    return _invokeError('stop');
  }

  static Future<FlutterVpnServiceError?> reload({
    required String configPath,
    required bool tunMode,
    required Duration timeout,
  }) async {
    if (DesktopCore.isDesktop) {
      final error = await DesktopCore.reload(
        configPath: configPath,
        tunMode: tunMode,
        timeout: timeout,
      );
      return error == null ? null : FlutterVpnServiceError(error);
    }
    return _invokeError('reload', {
      'configPath': configPath,
      'tunMode': tunMode,
      'timeoutMs': timeout.inMilliseconds,
    });
  }

  static Future<FlutterVpnServiceState> getState() async {
    if (DesktopCore.isDesktop) return DesktopCore.state;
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
    if (DesktopCore.isDesktop) return DesktopCore.onStateChanged;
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
    if (DesktopCore.isDesktop) {
      return File(Platform.resolvedExecutable).parent;
    }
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
    // Desktop core is a child process; no privileged service to
    // authorize (Windows TUN elevation is handled by running the
    // app as admin, which the UI checks separately).
    if (DesktopCore.isDesktop) return true;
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
  ) async {
    if (DesktopCore.isDesktop) return null;
    return _invokeError('authorizeService', {
      'servicePath': servicePath,
      'password': password,
    });
  }

  static Future<FlutterVpnServiceError?> firewallAddPorts(
    List<int> ports,
    String exeName,
  ) async {
    if (DesktopCore.isDesktop) {
      final error = await DesktopCore.firewallAddPorts(ports, exeName);
      return error == null ? null : FlutterVpnServiceError(error);
    }
    return _invokeError('firewallAddPorts', {
      'ports': ports,
      'exeName': exeName,
    });
  }

  static Future<FlutterVpnServiceError?> setAlwaysOn(bool value) async {
    if (DesktopCore.isDesktop) {
      return FlutterVpnServiceError(
        'always-on VPN is an Android system setting; not applicable '
        'on desktop. Nothing was changed.',
      );
    }
    return _invokeError('setAlwaysOn', {'value': value});
  }

  /// Returns an error string, or null on success (existing call sites
  /// show the string directly).
  static Future<String?> setExcludeFromRecents(bool value) async {
    if (DesktopCore.isDesktop) return null; // Android-only concept.
    final error = await _invokeError('setExcludeFromRecents', {'value': value});
    return error?.message;
  }

  static Future<FlutterVpnServiceError?> hideDockIcon(bool hide) async {
    if (DesktopCore.isDesktop && !Platform.isMacOS) return null;
    return _invokeError('hideDockIcon', {'hide': hide});
  }

  /// Last [maxLines] core log lines captured by the native side
  /// (dial/DNS errors included), or '' when unavailable. Used to put
  /// the core's own reason into validation-failure messages instead
  /// of clash_api's generic "An error occurred in the delay test".
  static Future<String> getCoreLogTail({int maxLines = 40}) async {
    if (DesktopCore.isDesktop) {
      return DesktopCore.logTail(maxLines: maxLines);
    }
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

  /// Android nativeLibraryDir: the only directory Android 10+
  /// allows exec from, where CI places libusque.so (MASQUE engine).
  /// Null on desktop / when the native side is absent.
  static Future<String?> getNativeLibraryDir() async {
    if (DesktopCore.isDesktop) return null;
    try {
      return await _channel.invokeMethod<String>('getNativeLibraryDir');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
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
