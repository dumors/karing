// Local .srs rule-set file preparation tests. Asset loading is
// mocked; destinations are temp dirs.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/rule_set_files.dart';
import 'package:path/path.dart' as path;

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ruleset-test-');
  });
  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  AssetBytesLoader loaderFor(Map<String, List<int>> assets) {
    return (assetPath) async {
      final bytes = assets[assetPath];
      if (bytes == null) throw StateError('asset not found: $assetPath');
      return ByteData.sublistView(Uint8List.fromList(bytes));
    };
  }

  test('copies needed .srs from assets to runtime dir', () async {
    final result = await RuleSetFiles.ensure(
      needed: ['geosite:youtube', 'geoip:cn'],
      baseDir: tempDir.path,
      loader: loaderFor({
        'assets/datas/geosite/youtube.srs': [1, 2, 3],
        'assets/datas/geoip/cn.srs': [4, 5],
      }),
      assetLister: () async => const [],
    );
    expect(result.missing, isEmpty);
    expect(result.copied, containsAll(['geosite:youtube', 'geoip:cn']));
    expect(result.dirs['geosite'], path.join(tempDir.path, 'geosite'));
    final copied = File(path.join(tempDir.path, 'geosite', 'youtube.srs'));
    expect(await copied.readAsBytes(), [1, 2, 3]);
    expect(result.isAvailable('geosite', 'youtube'), isTrue);
  });

  test('existing non-empty file is kept, asset not reloaded', () async {
    final dir = Directory(path.join(tempDir.path, 'geosite'));
    await dir.create(recursive: true);
    await File(path.join(dir.path, 'cn.srs')).writeAsBytes([9, 9]);
    var loads = 0;
    final result = await RuleSetFiles.ensure(
      needed: ['geosite:cn'],
      baseDir: tempDir.path,
      loader: (assetPath) async {
        loads++;
        throw StateError('should not load');
      },
      assetLister: () async => const [],
    );
    expect(loads, 0);
    expect(result.present, ['geosite:cn']);
    expect(await File(path.join(dir.path, 'cn.srs')).readAsBytes(), [9, 9]);
  });

  test('missing asset is reported missing with warning, not faked', () async {
    final result = await RuleSetFiles.ensure(
      needed: ['geosite:no-such-site'],
      baseDir: tempDir.path,
      loader: loaderFor(const {}),
      assetLister: () async => const ['assets/datas/geosite/cn.srs'],
    );
    expect(result.missing, ['geosite:no-such-site']);
    expect(result.warnings, isNotEmpty);
    expect(result.isAvailable('geosite', 'no-such-site'), isFalse);
    expect(
      await File(
        path.join(tempDir.path, 'geosite', 'no-such-site.srs'),
      ).exists(),
      isFalse,
    );
  });

  test('case-insensitive asset fallback (geoip ABC.srs)', () async {
    final result = await RuleSetFiles.ensure(
      needed: ['geoip:abc'],
      baseDir: tempDir.path,
      loader: loaderFor({
        'assets/datas/geoip/ABC.srs': [7],
      }),
      assetLister: () async => const ['assets/datas/geoip/ABC.srs'],
    );
    expect(result.missing, isEmpty);
    expect(
      await File(path.join(tempDir.path, 'geoip', 'abc.srs')).exists(),
      isTrue,
    );
  });

  test('unsafe names and unknown kinds are skipped with warnings', () async {
    final result = await RuleSetFiles.ensure(
      needed: ['geosite:../escape', 'bogus:cn', 'geosite:'],
      baseDir: tempDir.path,
      loader: loaderFor(const {}),
      assetLister: () async => const [],
    );
    expect(result.copied, isEmpty);
    expect(result.warnings.length, 3);
    expect(await File(path.join(tempDir.path, 'escape.srs')).exists(), isFalse);
  });

  test('parseEntry / isBuiltInEntry', () {
    expect(RuleSetFiles.parseEntry('geosite:cn@ads'), ('geosite', 'cn@ads'));
    expect(RuleSetFiles.parseEntry('https://example.com/x.srs'), isNull);
    expect(RuleSetFiles.isBuiltInEntry('acl:360'), isTrue);
    expect(RuleSetFiles.isBuiltInEntry('https://example.com/x.srs'), isFalse);
  });
}
