// Launch-at-startup registration for desktop (Windows / Linux).
//
// Original Karing registers itself so it starts with the system and
// stays in the background (the `--launch-startup` argument tells the
// app it was system-started; see AppArgs). This fork's setting was a
// stub that always reported "not registered" and errored on toggle.
//
// Windows: HKCU\...\Run value `EasyLink` = `"<exe>" --launch-startup`
// via reg.exe, verified by reading the value back. A stale entry
// pointing at a different (moved/deleted) exe reports as NOT enabled
// so toggling the switch re-registers the current path instead of
// showing a green switch that launches nothing.
// Linux: XDG autostart `.desktop` file under ~/.config/autostart.
// Other platforms return an explicit error; nothing is faked.
import 'dart:io';

import 'package:karing/app/utils/app_args.dart';
import 'package:karing/app/utils/log.dart';

class DesktopLaunchAtStartup {
  DesktopLaunchAtStartup._();

  static const String windowsRunKey =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const String windowsValueName = 'EasyLink';
  static const String linuxDesktopFileName = 'easylink.desktop';

  /// Test hook: override the home directory used for the Linux
  /// autostart file.
  static String? homeOverride;

  /// The exact command line registered for [exePath].
  static String windowsRunCommand(String exePath) =>
      '"$exePath" ${AppArgs.launchStartup}';

  /// XDG autostart entry content for [exePath].
  static String linuxDesktopEntry(String exePath) =>
      '[Desktop Entry]\n'
      'Type=Application\n'
      'Name=EasyLink\n'
      'Exec="$exePath" ${AppArgs.launchStartup}\n'
      'Terminal=false\n'
      'X-GNOME-Autostart-enabled=true\n';

  /// Parse one REG_SZ value out of `reg query <key> /v <name>` output.
  /// Returns null when the value line is absent.
  static String? parseRegQueryValue(String output, String name) {
    for (final line in output.split('\n')) {
      final match = RegExp(
        '^\\s*${RegExp.escape(name)}\\s+REG_(?:SZ|EXPAND_SZ)\\s+(.*?)\\s*\$',
      ).firstMatch(line);
      if (match != null) return match.group(1);
    }
    return null;
  }

  /// Whether a registered command line launches [exePath] (quoted or
  /// not). Windows paths compare case-insensitively.
  static bool commandReferencesExe(
    String command,
    String exePath, {
    bool windows = false,
  }) {
    var cmd = command.trim();
    var exe = exePath.trim();
    if (windows) {
      cmd = cmd.toLowerCase();
      exe = exe.toLowerCase();
    }
    return cmd == exe ||
        cmd.startsWith('"$exe"') ||
        cmd.startsWith('$exe ') ||
        cmd.startsWith('$exe\t');
  }

  static File _linuxDesktopFile() {
    final configHome = homeOverride != null
        ? '$homeOverride/.config'
        : (Platform.environment['XDG_CONFIG_HOME'] ??
              '${Platform.environment['HOME'] ?? ''}/.config');
    return File('$configHome/autostart/$linuxDesktopFileName');
  }

  static Future<bool> isEnabled() async {
    final exe = Platform.resolvedExecutable;
    if (Platform.isWindows) {
      try {
        final result = await Process.run('reg', [
          'query',
          windowsRunKey,
          '/v',
          windowsValueName,
        ]);
        if (result.exitCode != 0) return false;
        final value = parseRegQueryValue(
          result.stdout.toString(),
          windowsValueName,
        );
        if (value == null) return false;
        return commandReferencesExe(value, exe, windows: true);
      } catch (e) {
        Log.w('DesktopLaunchAtStartup.isEnabled exception: $e');
        return false;
      }
    }
    if (Platform.isLinux) {
      try {
        final file = _linuxDesktopFile();
        if (!await file.exists()) return false;
        final content = await file.readAsString();
        return content
            .split('\n')
            .any(
              (line) =>
                  line.startsWith('Exec=') &&
                  commandReferencesExe(line.substring(5), exe),
            );
      } catch (e) {
        Log.w('DesktopLaunchAtStartup.isEnabled exception: $e');
        return false;
      }
    }
    return false;
  }

  /// Register/unregister. Returns an error message, or null on
  /// success (verified by reading the registration back).
  static Future<String?> setEnabled(bool enable) async {
    final exe = Platform.resolvedExecutable;
    if (Platform.isWindows) {
      try {
        if (enable) {
          final command = windowsRunCommand(exe);
          final result = await Process.run('reg', [
            'add',
            windowsRunKey,
            '/v',
            windowsValueName,
            '/t',
            'REG_SZ',
            '/d',
            command,
            '/f',
          ]);
          if (result.exitCode != 0) {
            return 'failed to register launch at startup: '
                '${result.stdout} ${result.stderr}';
          }
        } else {
          final result = await Process.run('reg', [
            'delete',
            windowsRunKey,
            '/v',
            windowsValueName,
            '/f',
          ]);
          // Non-zero also when the value was already absent; the
          // read-back below decides success, not this exit code.
          if (result.exitCode != 0) {
            Log.w(
              'DesktopLaunchAtStartup reg delete exit='
              '${result.exitCode} ${result.stderr}',
            );
          }
        }
      } catch (e) {
        return 'failed to change launch at startup: $e';
      }
      final nowEnabled = await isEnabled();
      if (nowEnabled != enable) {
        return 'launch at startup did not change as requested '
            '(registry reads ${nowEnabled ? 'registered' : 'not registered'}).';
      }
      return null;
    }
    if (Platform.isLinux) {
      try {
        final file = _linuxDesktopFile();
        if (enable) {
          await file.parent.create(recursive: true);
          await file.writeAsString(linuxDesktopEntry(exe), flush: true);
        } else if (await file.exists()) {
          await file.delete();
        }
      } catch (e) {
        return 'failed to change launch at startup: $e';
      }
      final nowEnabled = await isEnabled();
      if (nowEnabled != enable) {
        return 'launch at startup did not change as requested '
            '(autostart file reads ${nowEnabled ? 'present' : 'absent'}).';
      }
      return null;
    }
    return 'launch at startup is not implemented on this platform; '
        'the setting was NOT changed.';
  }
}
