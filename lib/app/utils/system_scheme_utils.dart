import 'dart:io';

import 'package:karing/app/utils/app_utils.dart';
import 'package:karing/app/utils/log.dart';
import 'package:path/path.dart' as path;

/// Registration of URL schemes (`karing://`, `clash://`, `sing-box://`)
/// with the operating system so subscription links open this app.
///
/// Windows uses the per-user registry (`HKCU\Software\Classes\<scheme>`)
/// via `reg.exe`; Linux uses a `.desktop` file plus `xdg-mime`. On
/// Android / iOS / macOS the `karing` scheme is declared statically in
/// the app manifest / plist, so there is nothing to register at runtime
/// and the foreign schemes cannot be claimed.
class SystemSchemeUtils {
  SystemSchemeUtils._();

  static String getAppScheme() => 'easylink';

  /// Legacy import scheme from subscription panels. Accepted on
  /// input only; EasyLink never generates karing:// links.
  static String getLegacyScheme() => 'karing';

  static String getKaringScheme() => getAppScheme();

  static bool isAppScheme(String? scheme) =>
      scheme == getAppScheme() || scheme == getLegacyScheme();

  static bool startsWithAppScheme(String value) =>
      value.startsWith('${getAppScheme()}://') ||
      value.startsWith('${getLegacyScheme()}://');

  static String getClashScheme() => 'clash';

  static String getSingboxScheme() => 'sing-box';

  static String getKaringSchemeWith() => '${getKaringScheme()}://';

  static String getClashSchemeWith() => '${getClashScheme()}://';

  static String getSingboxSchemeWith() => '${getSingboxScheme()}://';

  static bool isRegistered(String scheme) {
    try {
      if (Platform.isWindows) {
        final ProcessResult result = Process.runSync('reg', [
          'query',
          'HKCU\\Software\\Classes\\$scheme\\shell\\open\\command',
          '/ve',
        ]);
        if (result.exitCode != 0) {
          return false;
        }
        return result.stdout.toString().toLowerCase().contains(
          path.basename(Platform.resolvedExecutable).toLowerCase(),
        );
      }
      if (Platform.isLinux) {
        final File desktop = File(_linuxDesktopPath(scheme));
        if (!desktop.existsSync()) {
          return false;
        }
        final ProcessResult result = Process.runSync('xdg-mime', [
          'query',
          'default',
          'x-scheme-handler/$scheme',
        ]);
        return result.stdout.toString().trim() ==
            path.basename(_linuxDesktopPath(scheme));
      }
      // Statically declared in the manifest / plist.
      return scheme == getKaringScheme();
    } catch (err) {
      Log.w('SystemSchemeUtils.isRegistered $scheme exception: $err');
      return false;
    }
  }

  /// Register [scheme] for this executable. Returns an error string, or
  /// null on success.
  static Future<String?> register(String scheme) async {
    try {
      if (Platform.isWindows) {
        return _registerWindows(scheme);
      }
      if (Platform.isLinux) {
        return await _registerLinux(scheme);
      }
      if (scheme == getKaringScheme()) {
        return null; // declared statically
      }
      return 'registering scheme $scheme is not supported on '
          '${Platform.operatingSystem}';
    } catch (err) {
      return err.toString();
    }
  }

  /// Remove the registration. Returns an error string, or null.
  static String? unregister(String scheme) {
    try {
      if (Platform.isWindows) {
        final ProcessResult result = Process.runSync('reg', [
          'delete',
          'HKCU\\Software\\Classes\\$scheme',
          '/f',
        ]);
        return result.exitCode == 0
            ? null
            : 'reg delete failed: ${result.stderr}';
      }
      if (Platform.isLinux) {
        final File desktop = File(_linuxDesktopPath(scheme));
        if (desktop.existsSync()) {
          desktop.deleteSync();
        }
        Process.runSync('update-desktop-database', [
          path.dirname(_linuxDesktopPath(scheme)),
        ]);
        return null;
      }
      return 'unregistering scheme $scheme is not supported on '
          '${Platform.operatingSystem}';
    } catch (err) {
      return err.toString();
    }
  }

  static String? _registerWindows(String scheme) {
    final String exe = Platform.resolvedExecutable;
    final List<List<String>> commands = [
      [
        'add',
        'HKCU\\Software\\Classes\\$scheme',
        '/ve',
        '/d',
        'URL:$scheme Protocol',
        '/f',
      ],
      [
        'add',
        'HKCU\\Software\\Classes\\$scheme',
        '/v',
        'URL Protocol',
        '/d',
        '',
        '/f',
      ],
      [
        'add',
        'HKCU\\Software\\Classes\\$scheme\\DefaultIcon',
        '/ve',
        '/d',
        '"$exe",0',
        '/f',
      ],
      [
        'add',
        'HKCU\\Software\\Classes\\$scheme\\shell\\open\\command',
        '/ve',
        '/d',
        '"$exe" "%1"',
        '/f',
      ],
    ];
    for (final List<String> args in commands) {
      final ProcessResult result = Process.runSync('reg', args);
      if (result.exitCode != 0) {
        return 'reg ${args.join(' ')} failed: ${result.stderr}';
      }
    }
    return null;
  }

  static String _linuxDesktopPath(String scheme) {
    final String home = Platform.environment['HOME'] ?? '';
    final String dataHome =
        Platform.environment['XDG_DATA_HOME'] ??
        path.join(home, '.local', 'share');
    return path.join(
      dataHome,
      'applications',
      '${AppUtils.getId()}-$scheme.desktop',
    );
  }

  static Future<String?> _registerLinux(String scheme) async {
    final String exe = Platform.resolvedExecutable;
    final File desktop = File(_linuxDesktopPath(scheme));
    await desktop.parent.create(recursive: true);
    await desktop.writeAsString(
      '[Desktop Entry]\n'
      'Type=Application\n'
      'Name=${AppUtils.getName()} ($scheme)\n'
      'Exec="$exe" %u\n'
      'Terminal=false\n'
      'MimeType=x-scheme-handler/$scheme;\n'
      'NoDisplay=true\n',
    );
    ProcessResult result = Process.runSync('update-desktop-database', [
      desktop.parent.path,
    ]);
    if (result.exitCode != 0) {
      Log.w('update-desktop-database failed: ${result.stderr}');
    }
    result = Process.runSync('xdg-mime', [
      'default',
      path.basename(desktop.path),
      'x-scheme-handler/$scheme',
    ]);
    if (result.exitCode != 0) {
      return 'xdg-mime default failed: ${result.stderr}';
    }
    return null;
  }
}
