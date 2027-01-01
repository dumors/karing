import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/app_utils.dart';

void main() {
  group('AppUtils.normalizePackageVersion', () {
    test('split-per-abi arm64 versionCode restores the pubspec build', () {
      // flutter build apk --split-per-abi: 3212 + 2000 (arm64-v8a).
      expect(
        AppUtils.normalizePackageVersion('1.2.29', '5212'),
        AppUtils.getBuildinVersion(),
      );
    });

    test('split-per-abi armv7 versionCode restores the pubspec build', () {
      // 3212 + 1000 (armeabi-v7a), the TV package shape.
      expect(
        AppUtils.normalizePackageVersion('1.2.29', '4212'),
        AppUtils.getBuildinVersion(),
      );
    });

    test('unsplit build number passes through unchanged', () {
      expect(
        AppUtils.normalizePackageVersion('1.2.29', '3212'),
        AppUtils.getBuildinVersion(),
      );
    });

    test('empty build number returns the plain version', () {
      expect(AppUtils.normalizePackageVersion('1.2.29', ''), '1.2.29');
    });

    test('a genuinely different build is not normalized away', () {
      expect(AppUtils.normalizePackageVersion('1.2.29', '9999'), '1.2.29.9999');
      expect(AppUtils.normalizePackageVersion('1.2.29', '6212'), '1.2.29.6212');
      expect(AppUtils.normalizePackageVersion('1.2.30', '5212'), '1.2.30.3212');
    });

    test('non-numeric build number passes through unchanged', () {
      expect(
        AppUtils.normalizePackageVersion('1.2.29', 'abc'),
        '1.2.29.abc',
      );
    });
  });
}
