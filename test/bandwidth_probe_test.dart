// Bandwidth probe against a local speed server simulating the
// real-device failure modes: 42KB homepage first target, dead
// target, slow exit, fast exit.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/bandwidth_probe.dart';

void main() {
  late HttpServer server;
  late String base;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final path = request.uri.path;
      if (path == '/small') {
        // The 42KB homepage that used to fail every probe.
        request.response.add(List.filled(42 * 1024, 65));
      } else if (path == '/big') {
        request.response.add(List.filled(2 * 1024 * 1024, 66));
      } else if (path == '/slow') {
        // ~512KB over ~2s = ~2Mbps.
        for (var i = 0; i < 8; i++) {
          request.response.add(List.filled(64 * 1024, 67));
          await request.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      } else if (path == '/error') {
        request.response.statusCode = 403;
        request.response.write('blocked');
      }
      await request.response.close();
    });
  });

  tearDown(() async => server.close(force: true));

  test('42KB small target falls through to large file', () async {
    final result = await measureBandwidth(urls: ['$base/small', '$base/big']);
    expect(result.ok, isTrue);
    expect(result.usedUrl, '$base/big');
    expect(result.bytes, greaterThanOrEqualTo(kBandwidthMinBytes));
    expect(result.mbps, greaterThan(0));
  });

  test('HTTP error target falls through to next', () async {
    final result = await measureBandwidth(urls: ['$base/error', '$base/big']);
    expect(result.ok, isTrue);
    expect(result.usedUrl, '$base/big');
  });

  test('dead target falls through to next', () async {
    final result = await measureBandwidth(
      urls: ['http://127.0.0.1:1/big', '$base/big'],
    );
    expect(result.ok, isTrue);
  });

  test('slow exit measures low sustained Mbps, not failure', () async {
    final result = await measureBandwidth(urls: ['$base/slow']);
    expect(result.ok, isTrue);
    expect(result.mbps, lessThan(8));
    expect(result.mbps, greaterThan(0.5));
  });

  test('all targets too small = honest failure with byte count', () async {
    final result = await measureBandwidth(urls: ['$base/small']);
    expect(result.ok, isFalse);
    expect(result.bytes, 42 * 1024);
  });

  test('default targets are large files, never a homepage', () {
    for (final url in kBandwidthProbeUrls) {
      expect(url, isNot(contains('pornhub')));
      expect(url, isNot(contains('eporner')));
      expect(url, isNot(contains('youtube')));
    }
    expect(kBandwidthProbeUrls.first, contains('__down'));
  });
}
