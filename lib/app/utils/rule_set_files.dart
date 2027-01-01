// Local built-in rule-set (.srs) files: bundled assets -> runtime dir.
//
// The official sing-box core reads local rule-sets from filesystem
// paths; it cannot read Flutter assets (on Android they live inside
// the APK). So before generating a config that references
// geosite:/geoip:/acl: rule-sets, the needed .srs files are copied
// from assets/datas/<kind>/<name>.srs into a runtime-readable
// directory (PathUtils.ruleSetDir(), under the profile data dir) and
// the generated route.rule_set paths point there.
//
// Only files actually referenced by the current diversion rules are
// copied (the full geosite set is ~11MB / hundreds of files). A file
// that cannot be found/copied is reported in [RuleSetPrepareResult]
// warnings and must be skipped by config generation — never emitted
// as a path the core will crash on.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

/// Loads one bundled asset's bytes. Injectable for tests.
typedef AssetBytesLoader = Future<ByteData> Function(String assetPath);

/// Lists bundled asset paths (for case-insensitive lookup: some geoip
/// files ship upper-case, e.g. assets/datas/geoip/ABC.srs, while rule
/// names are lower-cased upstream; Android asset lookup is
/// case-sensitive). Injectable for tests.
typedef AssetLister = Future<List<String>> Function();

class RuleSetPrepareResult {
  /// kind -> runtime directory holding that kind's .srs files.
  /// Only kinds with at least one successfully prepared file (or an
  /// already-present file) are included.
  final Map<String, String> dirs = {};

  /// 'kind:name' entries copied during this call.
  final List<String> copied = [];

  /// 'kind:name' entries already present, copy skipped.
  final List<String> present = [];

  /// 'kind:name' entries whose asset could not be found/copied.
  /// Config generation must skip these (with the warning surfaced).
  final List<String> missing = [];

  final List<String> warnings = [];

  bool isAvailable(String kind, String name) =>
      !missing.contains('$kind:$name') && dirs.containsKey(kind);
}

class RuleSetFiles {
  RuleSetFiles._();

  static const List<String> kinds = ['geosite', 'geoip', 'acl'];

  static String assetPath(String kind, String name) =>
      'assets/datas/$kind/$name.srs';

  /// A rule-set name is a single file stem: reject anything that could
  /// escape the rule-set directory.
  static bool isSafeName(String name) =>
      name.isNotEmpty &&
      !name.contains('/') &&
      !name.contains('\\') &&
      !name.contains('..') &&
      !name.startsWith('.');

  static bool isBuiltInEntry(String entry) {
    final sep = entry.indexOf(':');
    if (sep <= 0) return false;
    return kinds.contains(entry.substring(0, sep).trim().toLowerCase());
  }

  /// Parse 'geosite:cn' -> (kind, name); null when malformed/unsafe.
  static (String, String)? parseEntry(String entry) {
    final sep = entry.indexOf(':');
    if (sep <= 0) return null;
    final kind = entry.substring(0, sep).trim().toLowerCase();
    final name = entry.substring(sep + 1).trim();
    if (!kinds.contains(kind) || !isSafeName(name)) return null;
    return (kind, name);
  }

  static Future<List<String>> _defaultAssetLister() async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      return manifest.listAssets();
    } catch (_) {
      return const [];
    }
  }

  /// Ensure every needed 'kind:name' .srs exists under
  /// baseDir/kind/name.srs, copying from bundled assets when
  /// missing or empty. Existing non-empty files are kept as-is
  /// (clean-cache deletes the profile data dir and prepareFiles()
  /// re-copies, which is how updated bundled files land).
  static Future<RuleSetPrepareResult> ensure({
    required Iterable<String> needed,
    required String baseDir,
    AssetBytesLoader? loader,
    AssetLister? assetLister,
  }) async {
    final result = RuleSetPrepareResult();
    final load = loader ?? rootBundle.load;
    List<String>? assetList;
    final seen = <String>{};

    for (final entry in needed) {
      final parsed = parseEntry(entry);
      if (parsed == null) {
        result.warnings.add(
          'rule-set "$entry" 格式无效（应为 geosite:/geoip:/acl: 名称），已跳过',
        );
        continue;
      }
      final (kind, name) = parsed;
      final key = '$kind:$name';
      if (!seen.add(key)) continue;
      final dir = path.join(baseDir, kind);
      final dest = File(path.join(dir, '$name.srs'));
      try {
        if (await dest.exists() && await dest.length() > 0) {
          result.dirs[kind] = dir;
          result.present.add(key);
          continue;
        }
        await Directory(dir).create(recursive: true);
        ByteData bytes;
        try {
          bytes = await load(assetPath(kind, name));
        } catch (_) {
          // Case-insensitive fallback via the asset manifest.
          assetList ??= await (assetLister ?? _defaultAssetLister)();
          final wanted = assetPath(kind, name).toLowerCase();
          final match = assetList.where((a) => a.toLowerCase() == wanted);
          if (match.isEmpty) rethrow;
          bytes = await load(match.first);
        }
        // Write-then-rename so a killed copy never leaves a truncated
        // .srs the core would fail to parse.
        final tmp = File('${dest.path}.tmp');
        await tmp.writeAsBytes(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
          flush: true,
        );
        await tmp.rename(dest.path);
        result.dirs[kind] = dir;
        result.copied.add(key);
      } catch (e) {
        result.missing.add(key);
        result.warnings.add(
          'rule-set $key 本地文件准备失败（${assetPath(kind, name)}: $e），'
          '该分流条件已跳过，不会生成核心无法加载的配置',
        );
      }
    }
    return result;
  }
}
