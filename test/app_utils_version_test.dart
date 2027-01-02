import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/app_utils.dart';

void main() {
  // Regression guard (2027-01-02): pubspec build was bumped 3213 -> 3215
  // without updating AppUtils.getBuildinVersion(), so the launch check
  // rejected the installed package as invalid version. Derive expectations
  // from pubspec.yaml itself so any future desync fails CI, not the user.
  final pubspec = File('pubspec.yaml').readAsStringSync();
  final match = RegExp(
    r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$',
    multiLine: true,
  ).firstMatch(pubspec);
  final display = match!.group(1)!;
  final build = int.parse(match.group(2)!);

  group('EasyLink version scheme', () {
    test('display version restarts at 0.0.1', () {
      expect(AppUtils.getDisplayVersion(), '0.0.1');
      expect(display, AppUtils.getDisplayVersion());
    });

    test('buildin version matches pubspec exactly', () {
      expect(AppUtils.getBuildinVersion(), '$display.$build');
    });
  });

  group('AppUtils.normalizePackageVersion', () {
    test('split-per-abi arm64 versionCode restores the pubspec build', () {
      expect(
        AppUtils.normalizePackageVersion(display, '${build + 2000}'),
        AppUtils.getBuildinVersion(),
      );
    });

    test('split-per-abi armv7 versionCode restores the pubspec build', () {
      expect(
        AppUtils.normalizePackageVersion(display, '${build + 1000}'),
        AppUtils.getBuildinVersion(),
      );
    });

    test('split-per-abi x86_64 versionCode restores the pubspec build', () {
      expect(
        AppUtils.normalizePackageVersion(display, '${build + 4000}'),
        AppUtils.getBuildinVersion(),
      );
    });

    test('unsplit build number passes through unchanged', () {
      expect(
        AppUtils.normalizePackageVersion(display, '$build'),
        AppUtils.getBuildinVersion(),
      );
    });

    test('empty build number returns the plain version', () {
      expect(AppUtils.normalizePackageVersion(display, ''), display);
    });

    test('a genuinely different build is not normalized away', () {
      expect(
        AppUtils.normalizePackageVersion(display, '${build + 3000}'),
        '$display.${build + 3000}',
      );
      expect(
        AppUtils.normalizePackageVersion('0.0.2', '${build + 2000}'),
        '0.0.2.$build',
      );
    });

    test('previous upstream-numbered build does not pass as current', () {
      expect(
        AppUtils.normalizePackageVersion('1.2.29', '5212'),
        isNot(AppUtils.getBuildinVersion()),
      );
    });

    test('non-numeric build number passes through unchanged', () {
      expect(AppUtils.normalizePackageVersion(display, 'abc'), '$display.abc');
    });
  });
}
