// System-proxy control (Windows/macOS/Linux).
//
// Windows: HKCU Internet Settings registry (ProxyEnable /
// ProxyServer / ProxyOverride) via reg.exe, plus a best-effort
// WinINet settings-changed broadcast so running apps pick it up.
// Other platforms: platform channel, explicit error until a native
// implementation lands. [isEnabled] returns false when unknown
// rather than claiming the system proxy is set.
import 'dart:io';

import 'package:flutter/services.dart';

class ProxyManager {
  static const MethodChannel _channel = MethodChannel(
    'vpn_service/proxy_manager',
  );

  static const String notImplementedMessage =
      'system proxy control is not implemented on this platform yet; '
      'the system proxy was NOT changed.';

  static const String _internetSettingsKey =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';

  /// Enable/disable the OS system proxy pointing at host:port.
  /// Returns an error message, or null on success.
  static Future<String?> setSystemProxy(
    bool enable, {
    String host = '127.0.0.1',
    int port = 0,
    List<String> bypassDomains = const [],
  }) async {
    if (Platform.isWindows) {
      return _setWindowsSystemProxy(
        enable,
        host: host,
        port: port,
        bypassDomains: bypassDomains,
      );
    }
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
    if (Platform.isWindows) {
      try {
        final result = await Process.run('reg', [
          'query',
          _internetSettingsKey,
          '/v',
          'ProxyEnable',
        ]);
        if (result.exitCode != 0) return false;
        // Output line: "    ProxyEnable    REG_DWORD    0x1"
        return RegExp(
          r'ProxyEnable\s+REG_DWORD\s+0x1\b',
        ).hasMatch(result.stdout.toString());
      } catch (_) {
        return false;
      }
    }
    try {
      return await _channel.invokeMethod<bool>('isSystemProxyEnabled') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<String?> _regAdd(String name, String type, String data) async {
    final result = await Process.run('reg', [
      'add',
      _internetSettingsKey,
      '/v',
      name,
      '/t',
      type,
      '/d',
      data,
      '/f',
    ]);
    if (result.exitCode != 0) {
      return 'reg add $name failed: ${result.stdout} ${result.stderr}';
    }
    return null;
  }

  static Future<String?> _setWindowsSystemProxy(
    bool enable, {
    required String host,
    required int port,
    required List<String> bypassDomains,
  }) async {
    try {
      if (enable) {
        if (port <= 0) {
          return 'system proxy port is not set; proxy was NOT enabled.';
        }
        var error = await _regAdd('ProxyServer', 'REG_SZ', '$host:$port');
        if (error != null) return error;
        final bypass = <String>{
          ...bypassDomains.where((d) => d.trim().isNotEmpty),
          '<local>',
        }.join(';');
        error = await _regAdd('ProxyOverride', 'REG_SZ', bypass);
        if (error != null) return error;
        error = await _regAdd('ProxyEnable', 'REG_DWORD', '1');
        if (error != null) return error;
      } else {
        final error = await _regAdd('ProxyEnable', 'REG_DWORD', '0');
        if (error != null) return error;
      }
    } catch (e) {
      return 'failed to change Windows system proxy: $e';
    }
    await _notifyWinInet();
    // Verify the registry actually reflects the request.
    final nowEnabled = await isEnabled();
    if (nowEnabled != enable) {
      return 'Windows system proxy did not change as requested '
          '(ProxyEnable reads ${nowEnabled ? 1 : 0}).';
    }
    return null;
  }

  /// Best-effort INTERNET_OPTION_SETTINGS_CHANGED + REFRESH broadcast
  /// so already-running WinINet apps re-read the proxy settings.
  /// Registry state above is the source of truth either way.
  static Future<void> _notifyWinInet() async {
    const script = r'''
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class EasyLinkWinInet {
  [DllImport("wininet.dll", SetLastError=true)]
  public static extern bool InternetSetOption(IntPtr h, int o, IntPtr b, int l);
}
"@
[EasyLinkWinInet]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0) | Out-Null
[EasyLinkWinInet]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0) | Out-Null
''';
    try {
      await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        script,
      ]).timeout(const Duration(seconds: 10));
    } catch (_) {
      // Non-fatal: new processes read the registry directly.
    }
  }
}
