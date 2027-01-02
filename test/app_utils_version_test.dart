import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/app_utils.dart';

void main() {
  group('EasyLink version scheme', () {
    test('display version restarts at 0.0.1', () {
      expect(AppUtils.getDisplayVersion(), '0.0.1');
    });

    test('buildin version is 0.0.1 + monotonic build 3213', () {
      // Build number keeps rising (previous build 3212 / arm64
      // versionCode 5212); Android rejects versionCode downgrades.
      expect(AppUtils.getBuildinVersion(), '0.0.1.3213');
    });
  });

  group('AppUtils.normalizePackageVersion', () {
    test('split-per-abi arm64 versionCode restores the pubspec build', () {
      // flutter build apk --split-per-abi: 3213 + 2000 (arm64-v8a).
      expect(
        AppUtils.normalizePackageVersion('0.0.1', '5213'),
        AppUtils.getBuildinVersion(),
      );
    });

    test('split-per-abi armv7 versionCode restores the pubspec build', () {
      // 3213 + 1000 (armeabi-v7a), the TV package shape.
      expect(
        AppUtils.normalizePackageVersion('0.0.1', '4213'),
        AppUtils.getBuildinVersion(),
      );
    });

    test('unsplit build number passes through unchanged', () {
      expect(
        AppUtils.normalizePackageVersion('0.0.1', '3213'),
        AppUtils.getBuildinVersion(),
      );
    });

    test('empty build number returns the plain version', () {
      expect(AppUtils.normalizePackageVersion('0.0.1', ''), '0.0.1');
    });

    test('a genuinely different build is not normalized away', () {
      expect(AppUtils.normalizePackageVersion('0.0.1', '9999'), '0.0.1.9999');
      expect(AppUtils.normalizePackageVersion('0.0.1', '6213'), '0.0.1.6213');
      expect(AppUtils.normalizePackageVersion('0.0.2', '5213'), '0.0.2.3213');
    });

    test('previous upstream-numbered build does not pass as current', () {
      expect(
        AppUtils.normalizePackageVersion('1.2.29', '5212'),
        isNot(AppUtils.getBuildinVersion()),
      );
    });

    test('non-numeric build number passes through unchanged', () {
      expect(AppUtils.normalizePackageVersion('0.0.1', 'abc'), '0.0.1.abc');
    });
  });
}
