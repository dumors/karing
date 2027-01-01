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

  /// Normalize a package version/build-number pair to the four-part form
  /// of [getBuildinVersion].
  ///
  /// `flutter build apk --split-per-abi` offsets the Android versionCode
  /// by an ABI multiple of 1000 (arm64-v8a adds 2000, armeabi-v7a adds
  /// 1000, x86_64 adds 4000), so pubspec build 3212 installs as
  /// versionCode 5212 on arm64 and PackageInfo reports buildNumber
  /// '5212'. The offset is ambiguous on its own (an unsplit 3212 and a
  /// split 1212+2000 look alike), so it is only stripped when doing so
  /// lands exactly on the expected build number; anything else is
  /// returned untouched and the launch check still rejects it.
  static String normalizePackageVersion(
    String version,
    String buildNumber, {
    String? expectedBuildNumber,
  }) {
    if (buildNumber.isEmpty) {
      return version;
    }
    final expected =
        expectedBuildNumber ?? getBuildinVersion().split('.').last;
    final build = int.tryParse(buildNumber);
    final expectedValue = int.tryParse(expected);
    if (build != null && expectedValue != null && build > expectedValue) {
      final offset = build - expectedValue;
      if (offset == 1000 || offset == 2000 || offset == 4000) {
        return '$version.$expected';
      }
    }
    return '$version.$buildNumber';
  }

  /// Version reported by the installed package, normalized to the same
  /// four-part form as [getBuildinVersion].
  static Future<String> getPackgetVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return normalizePackageVersion(info.version, info.buildNumber);
    } catch (_) {
      return '';
    }
  }

  static String getTermsOfServiceUrl() =>
      'https://dot.karing.app/terms_of_service.txt';
}
