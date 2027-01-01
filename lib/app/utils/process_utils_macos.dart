import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:karing/app/utils/log.dart';
import 'package:path/path.dart' as path;

/// One installed macOS app (display name + bundle identifier).
class MacosProcessInfo {
  String name = '';
  String identifier = '';

  /// Path of the `.app` bundle, when known.
  String appPath = '';

  Image? icon;

  /// Whether the bundle ships an icon worth loading.
  bool hasIcon = false;

  MacosProcessInfo();
}

/// macOS installed-app listing for per-app rules / connection icons.
///
/// Degraded implementation: scans the standard Applications folders and
/// reads each bundle's Info.plist with `plutil`; icons are converted
/// from `.icns` with `sips`. Safe empty results off macOS.
class ProcessUtilsMacos {
  ProcessUtilsMacos._();

  static Future<List<MacosProcessInfo>> getProcessList() async {
    if (!Platform.isMacOS) {
      return [];
    }
    final Map<String, MacosProcessInfo> byIdentifier = {};
    final String home = Platform.environment['HOME'] ?? '';
    final List<String> roots = [
      '/Applications',
      '/System/Applications',
      if (home.isNotEmpty) path.join(home, 'Applications'),
    ];
    for (final String root in roots) {
      try {
        final Directory dir = Directory(root);
        if (!await dir.exists()) {
          continue;
        }
        await for (final FileSystemEntity entity in dir.list(
          followLinks: false,
        )) {
          if (!entity.path.toLowerCase().endsWith('.app')) {
            continue;
          }
          final MacosProcessInfo? info = await _readApp(entity.path);
          if (info != null && info.identifier.isNotEmpty) {
            byIdentifier.putIfAbsent(info.identifier, () => info);
          }
        }
      } catch (err) {
        Log.w('ProcessUtilsMacos scan $root exception: $err');
      }
    }
    final List<MacosProcessInfo> result = byIdentifier.values.toList();
    result.sort(
      (MacosProcessInfo a, MacosProcessInfo b) =>
          a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    return result;
  }

  static Future<MacosProcessInfo?> _readApp(String appPath) async {
    try {
      final String plistPath = path.join(appPath, 'Contents', 'Info.plist');
      if (!await File(plistPath).exists()) {
        return null;
      }
      final ProcessResult result = await Process.run('plutil', [
        '-convert',
        'json',
        '-o',
        '-',
        plistPath,
      ]);
      if (result.exitCode != 0) {
        return null;
      }
      final dynamic decoded = jsonDecode(result.stdout.toString());
      if (decoded is! Map) {
        return null;
      }
      final MacosProcessInfo info = MacosProcessInfo();
      info.identifier = decoded['CFBundleIdentifier']?.toString() ?? '';
      info.name =
          (decoded['CFBundleDisplayName'] ??
                  decoded['CFBundleName'] ??
                  path.basenameWithoutExtension(appPath))
              .toString();
      info.appPath = appPath;
      final dynamic iconFile = decoded['CFBundleIconFile'];
      info.hasIcon =
          (iconFile != null && iconFile.toString().isNotEmpty) ||
          decoded['CFBundleIconName'] != null;
      if (!info.hasIcon) {
        final Directory resources = Directory(
          path.join(appPath, 'Contents', 'Resources'),
        );
        if (await resources.exists()) {
          await for (final FileSystemEntity entity in resources.list()) {
            if (entity.path.toLowerCase().endsWith('.icns')) {
              info.hasIcon = true;
              break;
            }
          }
        }
      }
      return info;
    } catch (_) {
      return null;
    }
  }

  /// Icon for [identifier], which may be a bundle id (per-app screen)
  /// or a process name / executable path (connections screen), so
  /// matching is deliberately loose.
  static Future<Image?> getProcessIcon(
    List<MacosProcessInfo> list,
    String identifier,
  ) async {
    if (!Platform.isMacOS || identifier.isEmpty) {
      return null;
    }
    MacosProcessInfo? target;
    for (final MacosProcessInfo info in list) {
      if (info.identifier == identifier ||
          info.name == identifier ||
          info.appPath == identifier ||
          (info.appPath.isNotEmpty && identifier.startsWith(info.appPath)) ||
          path.basenameWithoutExtension(identifier) == info.name) {
        target = info;
        break;
      }
    }
    if (target == null || target.appPath.isEmpty) {
      return null;
    }
    if (target.icon != null) {
      return target.icon;
    }
    try {
      final Directory resources = Directory(
        path.join(target.appPath, 'Contents', 'Resources'),
      );
      if (!await resources.exists()) {
        return null;
      }
      File? icns;
      await for (final FileSystemEntity entity in resources.list()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.icns')) {
          icns = entity;
          break;
        }
      }
      if (icns == null) {
        return null;
      }
      final Directory temp = await Directory.systemTemp.createTemp(
        'karing_icon',
      );
      final String pngPath = path.join(temp.path, 'icon.png');
      final ProcessResult result = await Process.run('sips', [
        '-s',
        'format',
        'png',
        '-Z',
        '128',
        icns.path,
        '--out',
        pngPath,
      ]).timeout(const Duration(seconds: 10));
      Image? image;
      final File png = File(pngPath);
      if (result.exitCode == 0 && await png.exists()) {
        final Uint8List bytes = await png.readAsBytes();
        if (bytes.isNotEmpty) {
          image = Image.memory(bytes);
        }
      }
      try {
        await temp.delete(recursive: true);
      } catch (_) {}
      target.icon = image;
      return image;
    } catch (err) {
      Log.w('ProcessUtilsMacos.getProcessIcon $identifier exception: $err');
      return null;
    }
  }
}
