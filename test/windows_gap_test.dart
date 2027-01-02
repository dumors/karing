// Windows-gap fixes vs original Karing: launch-at-startup
// registration, system-proxy backup/restore parsing, TUN preflight.
// Registry writes themselves need a Windows host; everything that
// can be decided off Windows is covered here.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/desktop_launch_at_startup.dart';
import 'package:vpn_service/desktop_core.dart';
import 'package:vpn_service/proxy_manager.dart';

void main() {
  group('DesktopLaunchAtStartup', () {
    test('windows run command quotes exe and passes startup arg', () {
      expect(
        DesktopLaunchAtStartup.windowsRunCommand(
          r'C:\Program Files\EasyLink\EasyLink.exe',
        ),
        r'"C:\Program Files\EasyLink\EasyLink.exe" --launch-startup',
      );
    });

    test('parses REG_SZ value from reg query output', () {
      const output =
          '\nHKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\'
          'CurrentVersion\\Run\n'
          '    EasyLink    REG_SZ    "C:\\Apps\\EasyLink.exe" '
          '--launch-startup\n'
          '    Other    REG_SZ    C:\\other.exe\n';
      expect(
        DesktopLaunchAtStartup.parseRegQueryValue(output, 'EasyLink'),
        r'"C:\Apps\EasyLink.exe" --launch-startup',
      );
      expect(
        DesktopLaunchAtStartup.parseRegQueryValue(output, 'Missing'),
        isNull,
      );
    });

    test('stale registration for a moved exe is not "enabled"', () {
      expect(
        DesktopLaunchAtStartup.commandReferencesExe(
          r'"C:\Old\EasyLink.exe" --launch-startup',
          r'C:\New\EasyLink.exe',
          windows: true,
        ),
        isFalse,
      );
      expect(
        DesktopLaunchAtStartup.commandReferencesExe(
          r'"c:\apps\easylink.exe" --launch-startup',
          r'C:\Apps\EasyLink.exe',
          windows: true,
        ),
        isTrue,
      );
    });

    test('linux autostart file round-trips through a temp home', () async {
      if (!Platform.isLinux) return;
      final tmp = await Directory.systemTemp.createTemp('easylink-autostart');
      addTearDown(() async {
        DesktopLaunchAtStartup.homeOverride = null;
        await tmp.delete(recursive: true);
      });
      DesktopLaunchAtStartup.homeOverride = tmp.path;
      expect(await DesktopLaunchAtStartup.isEnabled(), isFalse);
      expect(await DesktopLaunchAtStartup.setEnabled(true), isNull);
      expect(await DesktopLaunchAtStartup.isEnabled(), isTrue);
      final file = File('${tmp.path}/.config/autostart/easylink.desktop');
      expect(await file.readAsString(), contains('--launch-startup'));
      expect(await DesktopLaunchAtStartup.setEnabled(false), isNull);
      expect(await DesktopLaunchAtStartup.isEnabled(), isFalse);
      expect(await file.exists(), isFalse);
    });
  });

  group('ProxyManager backup/restore parsing', () {
    test('parses managed values, keeps PAC and DWORD spelling', () {
      const output =
          '\nHKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\'
          'CurrentVersion\\Internet Settings\n'
          '    ProxyEnable    REG_DWORD    0x1\n'
          '    ProxyServer    REG_SZ    proxy.corp.example:8080\n'
          '    ProxyOverride    REG_SZ    *.corp.example;<local>\n'
          '    AutoConfigURL    REG_SZ    http://corp.example/proxy.pac\n'
          '    UserAgent    REG_SZ    Mozilla/5.0\n';
      final settings = ProxyManager.parseRegQuerySettings(output);
      expect(settings['ProxyEnable'], '0x1');
      expect(settings['ProxyServer'], 'proxy.corp.example:8080');
      expect(settings['AutoConfigURL'], 'http://corp.example/proxy.pac');
      expect(settings.containsKey('UserAgent'), isFalse);

      final backup = ProxyManager.backupFromSettings(settings);
      expect(backup['ProxyOverride'], '*.corp.example;<local>');
    });

    test('absent values back up as null so restore deletes them', () {
      final backup = ProxyManager.backupFromSettings({'ProxyEnable': '0x0'});
      expect(backup['ProxyEnable'], '0x0');
      expect(backup['ProxyServer'], isNull);
      expect(backup['AutoConfigURL'], isNull);
      expect(backup.keys, containsAll(ProxyManager.managedValues));
    });
  });

  group('DesktopCore TUN preflight', () {
    test('non-elevated Windows TUN fails before core launch', () {
      final error = DesktopCore.tunPreflightError(
        isWindows: true,
        tunMode: true,
        elevated: false,
        wintunPresent: true,
      );
      expect(error, contains('administrator'));
      expect(error, contains('NOT started'));
    });

    test('missing wintun.dll is reported, elevated TUN passes', () {
      expect(
        DesktopCore.tunPreflightError(
          isWindows: true,
          tunMode: true,
          elevated: true,
          wintunPresent: false,
        ),
        contains('wintun.dll'),
      );
      expect(
        DesktopCore.tunPreflightError(
          isWindows: true,
          tunMode: true,
          elevated: true,
          wintunPresent: true,
        ),
        isNull,
      );
      // System-proxy mode and non-Windows never need elevation.
      expect(
        DesktopCore.tunPreflightError(
          isWindows: true,
          tunMode: false,
          elevated: false,
          wintunPresent: false,
        ),
        isNull,
      );
      expect(
        DesktopCore.tunPreflightError(
          isWindows: false,
          tunMode: true,
          elevated: false,
          wintunPresent: false,
        ),
        isNull,
      );
    });
  });
}
