// System-proxy control (Windows/macOS/Linux).
//
// Windows: HKCU Internet Settings registry (ProxyEnable /
// ProxyServer / ProxyOverride / AutoConfigURL) via reg.exe, plus a
// best-effort WinINet settings-changed broadcast so running apps
// pick it up.
//
// The user's pre-existing proxy settings are backed up to a JSON
// file before we overwrite them and restored verbatim on disable
// (values that did not exist are deleted again). Without this,
// connecting once permanently destroyed a corporate/other-tool
// proxy or PAC (AutoConfigURL) setup: disable only flipped
// ProxyEnable to 0 and the original server was gone. The backup
// file also survives an app crash, so the next disable restores
// the original instead of leaving our dead 127.0.0.1 port behind.
// A leftover PAC URL is removed while our proxy is active because
// WinINet apps may prefer the PAC script over ProxyServer, which
// would silently bypass EasyLink while the switch shows on.
//
// Other platforms: platform channel, explicit error until a native
// implementation lands. [isEnabled] returns false when unknown
// rather than claiming the system proxy is set.
import 'dart:convert';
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

  /// Registry values we manage (and therefore back up / restore).
  static const List<String> managedValues = [
    'ProxyEnable',
    'ProxyServer',
    'ProxyOverride',
    'AutoConfigURL',
  ];

  /// Test hook: explicit backup-file path.
  static String? backupPathOverride;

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
      final settings = await _readWindowsSettings();
      return settings['ProxyEnable'] == '0x1';
    }
    try {
      return await _channel.invokeMethod<bool>('isSystemProxyEnabled') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Current Windows ProxyServer value ('' when unset / not Windows).
  /// Lets callers distinguish "a system proxy is on" from "OUR proxy
  /// is on" instead of trusting ProxyEnable alone.
  static Future<String> currentProxyServer() async {
    if (!Platform.isWindows) return '';
    final settings = await _readWindowsSettings();
    return settings['ProxyServer'] ?? '';
  }

  /// Parse `reg query <key>` output into name -> raw value for the
  /// managed values. REG_DWORD values keep reg.exe's hex spelling
  /// (e.g. `0x1`); absent values are simply not in the map.
  static Map<String, String> parseRegQuerySettings(String output) {
    final settings = <String, String>{};
    for (final line in output.split('\n')) {
      final match = RegExp(
        r'^\s+(\S+)\s+(REG_SZ|REG_EXPAND_SZ|REG_DWORD)\s+(.*?)\s*$',
      ).firstMatch(line);
      if (match == null) continue;
      final name = match.group(1)!;
      if (managedValues.contains(name)) {
        settings[name] = match.group(3)!;
      }
    }
    return settings;
  }

  /// Backup JSON shape: every managed value, null = did not exist.
  static Map<String, String?> backupFromSettings(
    Map<String, String> settings,
  ) => {for (final name in managedValues) name: settings[name]};

  static File _backupFile() {
    if (backupPathOverride != null && backupPathOverride!.isNotEmpty) {
      return File(backupPathOverride!);
    }
    final base =
        Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['APPDATA'] ??
        Directory.systemTemp.path;
    final sep = Platform.pathSeparator;
    return File('$base${sep}EasyLink${sep}system-proxy-backup.json');
  }

  static Future<Map<String, String>> _readWindowsSettings() async {
    try {
      final result = await Process.run('reg', ['query', _internetSettingsKey]);
      if (result.exitCode != 0) return {};
      return parseRegQuerySettings(result.stdout.toString());
    } catch (_) {
      return {};
    }
  }

  static Future<Map<String, String?>?> _readBackup() async {
    try {
      final file = _backupFile();
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      return {
        for (final name in managedValues) name: decoded[name]?.toString(),
      };
    } catch (_) {
      return null;
    }
  }

  static Future<void> _writeBackup(Map<String, String?> backup) async {
    final file = _backupFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(backup), flush: true);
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

  static Future<String?> _regDelete(String name) async {
    final result = await Process.run('reg', [
      'delete',
      _internetSettingsKey,
      '/v',
      name,
      '/f',
    ]);
    if (result.exitCode != 0) {
      // Already absent counts as deleted; verify by reading back.
      final settings = await _readWindowsSettings();
      if (!settings.containsKey(name)) return null;
      return 'reg delete $name failed: ${result.stdout} ${result.stderr}';
    }
    return null;
  }

  /// Restore a backup verbatim: null deletes the value, ProxyEnable
  /// goes back as a DWORD (backup holds reg.exe's `0x1`/`0x0`).
  static Future<String?> _restoreBackup(Map<String, String?> backup) async {
    for (final name in managedValues) {
      final value = backup[name];
      final String? error;
      if (value == null) {
        error = await _regDelete(name);
      } else if (name == 'ProxyEnable') {
        error = await _regAdd(
          name,
          'REG_DWORD',
          value == '0x1' || value == '1' ? '1' : '0',
        );
      } else {
        error = await _regAdd(name, 'REG_SZ', value);
      }
      if (error != null) return error;
    }
    return null;
  }

  static Future<String?> _setWindowsSystemProxy(
    bool enable, {
    required String host,
    required int port,
    required List<String> bypassDomains,
  }) async {
    var restoredUserProxy = false;
    try {
      if (enable) {
        if (port <= 0) {
          return 'system proxy port is not set; proxy was NOT enabled.';
        }
        final ours = '$host:$port';
        final current = await _readWindowsSettings();
        final existingBackup = await _readBackup();
        // Back up the user's settings before overwriting. If the
        // registry already points at us (reconnect, or a previous
        // run crashed), keep the older backup: it holds the real
        // original, backing up now would preserve our own values.
        if (existingBackup == null || current['ProxyServer'] != ours) {
          await _writeBackup(backupFromSettings(current));
        }
        String? error = await _regAdd('ProxyServer', 'REG_SZ', ours);
        if (error == null) {
          final bypass = <String>{
            ...bypassDomains.where((d) => d.trim().isNotEmpty),
            '<local>',
          }.join(';');
          error = await _regAdd('ProxyOverride', 'REG_SZ', bypass);
        }
        // PAC would shadow ProxyServer in WinINet apps.
        error ??= await _regDelete('AutoConfigURL');
        error ??= await _regAdd('ProxyEnable', 'REG_DWORD', '1');
        if (error != null) {
          final backup = await _readBackup();
          if (backup != null) await _restoreBackup(backup);
          return error;
        }
      } else {
        final backup = await _readBackup();
        if (backup != null) {
          restoredUserProxy = true;
          final error = await _restoreBackup(backup);
          if (error != null) return error;
          try {
            await _backupFile().delete();
          } catch (_) {
            // Restored already; a stale backup would only be
            // re-restored (same values) on the next disable.
          }
        } else {
          final error = await _regAdd('ProxyEnable', 'REG_DWORD', '0');
          if (error != null) return error;
        }
      }
    } catch (e) {
      return 'failed to change Windows system proxy: $e';
    }
    await _notifyWinInet();
    // Verify the registry actually reflects the request: on enable
    // the server must be ours, not just ProxyEnable=1 left over
    // from some other tool.
    final settings = await _readWindowsSettings();
    final nowEnabled = settings['ProxyEnable'] == '0x1';
    if (enable) {
      if (!nowEnabled || settings['ProxyServer'] != '$host:$port') {
        return 'Windows system proxy did not change as requested '
            '(ProxyEnable=${settings['ProxyEnable']}, '
            'ProxyServer=${settings['ProxyServer']}).';
      }
    } else if (nowEnabled && !restoredUserProxy) {
      // A restored backup may legitimately have ProxyEnable=1 (the
      // user's own proxy); only flag it when there was no backup
      // and we asked for a plain disable.
      return 'Windows system proxy did not change as requested '
          '(ProxyEnable reads 1).';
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
