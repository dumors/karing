// Desktop (Windows) core process management, exercised on POSIX
// with a fake core script: start must wait for the real
// "sing-box started" line, early exit must surface as an error with
// the log, stop must actually kill the child.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vpn_service/desktop_core.dart';
import 'package:vpn_service/state.dart';

void main() {
  group('DesktopCore', () {
    late Directory tmp;
    late File config;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('easylink-desktop-core');
      config = File('${tmp.path}/config.json')..writeAsStringSync('{}');
    });

    tearDown(() async {
      await DesktopCore.stop();
      DesktopCore.corePathOverride = null;
      await tmp.delete(recursive: true);
    });

    Future<File> fakeCore(String body) async {
      final script = File('${tmp.path}/sing-box')
        ..writeAsStringSync('#!/bin/sh\n$body\n');
      await Process.run('chmod', ['+x', script.path]);
      DesktopCore.corePathOverride = script.path;
      return script;
    }

    test('start waits for started line, state/log/stop are real', () async {
      if (Platform.isWindows) return; // shell-script fake core
      await fakeCore('echo "INFO sing-box started (0.01s)"; sleep 30');
      final error = await DesktopCore.start(
        configPath: config.path,
        tunMode: false,
        timeout: const Duration(seconds: 10),
      );
      expect(error, isNull);
      expect(DesktopCore.state, FlutterVpnServiceState.connected);
      expect(DesktopCore.logTail(), contains('sing-box started'));
      await DesktopCore.stop();
      expect(DesktopCore.state, FlutterVpnServiceState.disconnected);
    });

    test('core exiting during startup is an error with its log', () async {
      if (Platform.isWindows) return;
      await fakeCore('echo "FATAL bad config" >&2; exit 3');
      final error = await DesktopCore.start(
        configPath: config.path,
        tunMode: false,
        timeout: const Duration(seconds: 10),
      );
      expect(error, isNotNull);
      expect(error, contains('FATAL bad config'));
      expect(DesktopCore.state, FlutterVpnServiceState.disconnected);
    });

    test('missing core binary is an explicit error, never connected', () async {
      DesktopCore.corePathOverride = '${tmp.path}/no-such-core';
      // locateCore also checks exe-dir candidates; on the test host
      // none exist, so start must fail honestly. If a stray core is
      // present next to the test runner this expectation would be
      // wrong, so only assert the error path when locate finds none.
      if (DesktopCore.locateCore() != null) return;
      final error = await DesktopCore.start(
        configPath: config.path,
        tunMode: false,
        timeout: const Duration(seconds: 5),
      );
      expect(error, contains('not found'));
      expect(DesktopCore.state, FlutterVpnServiceState.disconnected);
    });

    // Real-core rig (local/manual): set EASYLINK_REAL_CORE to an
    // official sing-box binary and EASYLINK_REAL_CONFIG to a
    // generated config (mixed 13065 direct / clash_api 13057 /
    // secret test-secret, e.g. from core_start_config_test). This
    // exercises the exact Windows code path (child process +
    // system-proxy-style mixed inbound) on the dev host.
    test('real core: start, mixed request, /connections totals', () async {
      final core = Platform.environment['EASYLINK_REAL_CORE'];
      final cfg = Platform.environment['EASYLINK_REAL_CONFIG'];
      if (core == null || cfg == null) return;
      DesktopCore.corePathOverride = core;
      final error = await DesktopCore.start(
        configPath: cfg,
        tunMode: false,
        timeout: const Duration(seconds: 30),
      );
      expect(error, isNull, reason: DesktopCore.logTail(maxLines: 20));
      expect(DesktopCore.state, FlutterVpnServiceState.connected);

      final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      target.listen((req) {
        req.response
          ..contentLength = 65536
          ..add(List.filled(65536, 120))
          ..close();
      });
      try {
        final client = HttpClient()
          ..findProxy = (_) => 'PROXY 127.0.0.1:13065';
        final req = await client.getUrl(
          Uri.parse('http://127.0.0.1:${target.port}/'),
        );
        final resp = await req.close();
        final bytes = await resp.fold<int>(0, (a, b) => a + b.length);
        expect(bytes, 65536);
        client.close(force: true);

        final api = HttpClient()..findProxy = (_) => 'DIRECT';
        final apiReq = await api.getUrl(
          Uri.parse('http://127.0.0.1:13057/connections'),
        );
        apiReq.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer test-secret',
        );
        final apiResp = await apiReq.close();
        final body = await apiResp.transform(utf8.decoder).join();
        api.close(force: true);
        final snapshot = jsonDecode(body) as Map<String, dynamic>;
        expect(snapshot['downloadTotal'], greaterThan(0));
        expect(snapshot['uploadTotal'], greaterThan(0));
        expect(snapshot['memory'], greaterThan(0));
        expect(snapshot['connections'], isList);
      } finally {
        await target.close(force: true);
        await DesktopCore.stop();
      }
      expect(DesktopCore.state, FlutterVpnServiceState.disconnected);
    });

    test('missing config is an explicit error', () async {
      final error = await DesktopCore.start(
        configPath: '${tmp.path}/nope.json',
        tunMode: false,
        timeout: const Duration(seconds: 5),
      );
      expect(error, contains('not found'));
    });
  });
}
