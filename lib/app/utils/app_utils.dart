import 'package:package_info_plus/package_info_plus.dart';

/// Static identity of the app. The name/id/group id mirror the platform
/// project files (android applicationId, iOS/macOS entitlements); renaming
/// the fork means changing them here and there together.
class AppUtils {
  AppUtils._();

  static String getName() => 'EasyLink';

  static String getId() => 'com.dumors.easylink';

  /// App group shared with the network extension on Apple platforms.
  static String getGroupId() => 'group.com.dumors.easylink';

  /// Version baked into this build, in the four-part form
  /// `major.minor.patch.build` (pubspec `1.2.29+3212`). The launch check
  /// compares it against [getPackgetVersion], so bump both together with
  /// pubspec.yaml.
  static String getBuildinVersion() => '1.2.29.3212';

  /// Version reported by the installed package, normalized to the same
  /// four-part form as [getBuildinVersion].
  static Future<String> getPackgetVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.buildNumber.isEmpty) {
        return info.version;
      }
      return '${info.version}.${info.buildNumber}';
    } catch (_) {
      return '';
    }
  }

  static String getTermsOfServiceUrl() =>
      'https://dot.karing.app/terms_of_service.txt';
}
