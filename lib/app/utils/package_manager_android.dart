import 'dart:io';
import 'dart:typed_data';

import 'package:android_package_manager/android_package_manager.dart';
import 'package:flutter/widgets.dart';
import 'package:karing/app/utils/log.dart';

/// Placeholder [PackageInfo] for a package name that is no longer
/// installed (shown as removed in per-app lists).
class PackageInfoImpl extends PackageInfo {
  PackageInfoImpl(String packageName)
    : super(
        packageName: packageName,
        installLocation: AndroidInstallLocation.unspecified,
      );
}

/// Installed package plus display name and lazily loaded icon.
class PackageInfoEx {
  late PackageInfo info;
  String name = '';
  Image? icon;

  PackageInfoEx();
}

/// Android installed-app listing for per-app proxy / diversion rules.
/// Returns empty results off Android.
class PackageManagerAndroid {
  PackageManagerAndroid._();

  /// `ApplicationInfo.FLAG_SYSTEM`.
  static const int kAndroidFlagSystem = 1;

  /// Display name for packages that are no longer installed.
  static const String kRemoved = 'Removed';

  static Future<List<PackageInfoEx>> getInstalledPackages({
    bool Function(PackageInfo info)? onValid,
  }) async {
    if (!Platform.isAndroid) {
      return [];
    }
    try {
      final AndroidPackageManager pm = AndroidPackageManager();
      final List<PackageInfo>? packages = await pm.getInstalledPackages();
      if (packages == null) {
        return [];
      }
      final List<PackageInfoEx> result = [];
      for (final PackageInfo info in packages) {
        final String? packageName = info.packageName;
        if (packageName == null || packageName.isEmpty) {
          continue;
        }
        if (onValid != null && !onValid(info)) {
          continue;
        }
        String name = packageName;
        try {
          final String? label = await pm.getApplicationLabel(
            packageName: packageName,
          );
          if (label != null && label.isNotEmpty) {
            name = label;
          }
        } catch (_) {
          // Fall back to the package name.
        }
        result.add(
          PackageInfoEx()
            ..info = info
            ..name = name,
        );
      }
      return result;
    } catch (err) {
      Log.w('PackageManagerAndroid.getInstalledPackages exception: $err');
      return [];
    }
  }

  static Future<Image?> getInstalledPackageIcon(
    List<PackageInfoEx> list,
    String packageName,
  ) async {
    if (!Platform.isAndroid) {
      return null;
    }
    PackageInfoEx? target;
    for (final PackageInfoEx item in list) {
      if (item.info.packageName == packageName) {
        target = item;
        break;
      }
    }
    if (target?.icon != null) {
      return target!.icon;
    }
    try {
      final Uint8List? bytes = await AndroidPackageManager().getApplicationIcon(
        packageName: packageName,
      );
      if (bytes == null || bytes.isEmpty) {
        return null;
      }
      final Image image = Image.memory(bytes);
      target?.icon = image;
      return image;
    } catch (err) {
      Log.w(
        'PackageManagerAndroid.getInstalledPackageIcon '
        '$packageName exception: $err',
      );
      return null;
    }
  }

  static int sortByName(PackageInfoEx a, PackageInfoEx b) {
    final int byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    if (byName != 0) {
      return byName;
    }
    return (a.info.packageName ?? '').compareTo(b.info.packageName ?? '');
  }
}
