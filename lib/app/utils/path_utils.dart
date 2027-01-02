import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

/// Every on-disk location the app uses: profile/cache directories and the
/// file names inside them.
///
/// The file *names* are part of the backup format (zip white lists match on
/// them), so they must stay stable across versions. Async getters create
/// the directory they return; results are cached after first resolution.
class PathUtils {
  PathUtils._();

  static String? _profileDir;
  static String? _cacheDir;

  static String _exeDir() {
    try {
      return path.dirname(Platform.resolvedExecutable);
    } catch (_) {
      return Directory.current.path;
    }
  }

  static bool _isPC() =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  /// Directory that would hold the profile in portable mode: a `profile`
  /// folder next to the executable.
  static String profileDirForPortableMode() => path.join(_exeDir(), 'profile');

  /// Portable mode is on when the portable profile directory already
  /// exists next to the executable (desktop only). Turning it on is just
  /// creating that directory and copying the profile into it.
  static bool portableMode() {
    if (!_isPC()) {
      return false;
    }
    try {
      return Directory(profileDirForPortableMode()).existsSync();
    } catch (_) {
      return false;
    }
  }

  /// Main profile directory: settings, subscriptions, logs and databases
  /// all live here.
  static Future<String> profileDir() async {
    if (_profileDir != null) {
      return _profileDir!;
    }
    String dir;
    if (portableMode()) {
      dir = profileDirForPortableMode();
    } else {
      final support = await getApplicationSupportDirectory();
      dir = path.join(support.path, 'profile');
    }
    await Directory(dir).create(recursive: true);
    _profileDir = dir;
    return dir;
  }

  /// Subdirectory of the profile for bulk data (downloaded rule sets etc.)
  /// that "clear cache" may delete without touching settings.
  static Future<String> profileDataDir() async {
    final dir = path.join(await profileDir(), 'data');
    await Directory(dir).create(recursive: true);
    return dir;
  }

  /// Runtime directory for local built-in rule-set (.srs) files copied
  /// out of bundled assets (see RuleSetFiles). Lives under the profile
  /// data dir: "clear cache" deletes it and VPNService.prepareFiles()
  /// re-copies what the current diversion rules need. The core reads
  /// these paths directly, so they must be real files — on Android the
  /// assets inside the APK are not.
  static Future<String> ruleSetDir() async {
    final dir = path.join(await profileDataDir(), 'rulesets');
    await Directory(dir).create(recursive: true);
    return dir;
  }

  static Future<String> cacheDir() async {
    if (_cacheDir != null) {
      return _cacheDir!;
    }
    String dir;
    if (portableMode()) {
      dir = path.join(_exeDir(), 'cache');
    } else {
      try {
        dir = (await getApplicationCacheDirectory()).path;
      } catch (_) {
        dir = (await getTemporaryDirectory()).path;
      }
    }
    await Directory(dir).create(recursive: true);
    _cacheDir = dir;
    return dir;
  }

  static Future<String> backupDir() async {
    final dir = path.join(await profileDir(), 'backup');
    await Directory(dir).create(recursive: true);
    return dir;
  }

  static Future<String> webviewCacheDir() async {
    final dir = path.join(await cacheDir(), 'webview');
    await Directory(dir).create(recursive: true);
    return dir;
  }

  /// File name of the running executable, as installed.
  static String getExeName() =>
      Platform.isWindows ? 'EasyLink.exe' : 'EasyLink';

  /// The core service process shipped next to the app on desktop.
  static String serviceExeName() =>
      Platform.isWindows ? 'sing-box.exe' : 'sing-box';

  static String serviceExePath() =>
      path.join(_exeDir(), 'core', serviceExeName());

  /// Flutter asset bundle directory inside the installed app, used to check
  /// the install is complete.
  static String flutterAssetsDir() {
    final exeDir = _exeDir();
    final candidates = <String>[
      path.join(exeDir, 'data', 'flutter_assets'),
      path.join(
        exeDir,
        '..',
        'Frameworks',
        'App.framework',
        'Resources',
        'flutter_assets',
      ),
      path.join(exeDir, 'flutter_assets'),
    ];
    for (final candidate in candidates) {
      if (Directory(candidate).existsSync()) {
        return path.normalize(candidate);
      }
    }
    return candidates.first;
  }

  // --- File names (stable: they are matched in backup zip white lists) ---

  static String logFileName() => 'karing.log';
  static String serviceLogFileName() => 'service.log';
  static String serviceStdErrorFileName() => 'service_stderr.log';
  static String serviceCoreConfigFileName() => 'service_core_config.json';
  static String serviceConfigFileName() => 'service_config.json';
  static String subscribeFileName() => 'subscribe.json';
  static String diversionGroupFileName() => 'diversion_group.json';
  static String subscribeUseFileName() => 'subscribe_use.json';
  static String settingFileName() => 'setting.json';
  static String cloudflareWarpFileName() => 'cloudflare_warp.json';
  static String remoteConfigFileName() => 'remote_config.json';
  static String remoteISPConfigFileName() => 'remote_isp_config.json';
  static String ispNoticeFileName() => 'isp_notice.json';
  static String providerNoticeFileName() => 'provider_notice.json';
  static String providersConfigFileName() => 'providers_config.json';
  static String autoUpdateFileName() => 'auto_update.json';
  static String noticeFileName() => 'notice.json';
  static String storageFileName() => 'storage.json';
  static String statisticsDBFileName() => 'statistics.db';
  static String cacheDBFileName() => 'cache.db';

  // --- Full paths inside the profile directory ---

  static Future<String> _inProfile(String fileName) async =>
      path.join(await profileDir(), fileName);

  static Future<String> logFilePath() => _inProfile(logFileName());
  static Future<String> serviceLogFilePath() =>
      _inProfile(serviceLogFileName());
  static Future<String> serviceStdErrorFilePath() =>
      _inProfile(serviceStdErrorFileName());
  static Future<String> serviceCoreConfigFilePath() =>
      _inProfile(serviceCoreConfigFileName());
  static Future<String> serviceConfigFilePath() =>
      _inProfile(serviceConfigFileName());
  static Future<String> subscribeFilePath() => _inProfile(subscribeFileName());
  static Future<String> diversionGroupFilePath() =>
      _inProfile(diversionGroupFileName());
  static Future<String> subscribeUseFilePath() =>
      _inProfile(subscribeUseFileName());
  static Future<String> settingFilePath() => _inProfile(settingFileName());
  static Future<String> cloudflareWarpFilePath() =>
      _inProfile(cloudflareWarpFileName());
  static Future<String> remoteConfigFilePath() =>
      _inProfile(remoteConfigFileName());
  static Future<String> remoteISPConfigFilePath() =>
      _inProfile(remoteISPConfigFileName());
  static Future<String> ispNoticeFilePath() => _inProfile(ispNoticeFileName());
  static Future<String> providerNoticeFilePath() =>
      _inProfile(providerNoticeFileName());
  static Future<String> providersConfigFilePath() =>
      _inProfile(providersConfigFileName());
  static Future<String> autoUpdateFilePath() =>
      _inProfile(autoUpdateFileName());
  static Future<String> noticeFilePath() => _inProfile(noticeFileName());
  static Future<String> storageFilePath() => _inProfile(storageFileName());
  static Future<String> statisticsDBFilePath() =>
      _inProfile(statisticsDBFileName());
  static Future<String> cacheDBFilePath() => _inProfile(cacheDBFileName());

  /// Statistics database plus its SQLite sidecar files, for deletion.
  static Future<List<String>> statisticsDFilePaths() async {
    final db = await statisticsDBFilePath();
    return [db, '$db-shm', '$db-wal', '$db-journal'];
  }
}
