// VPNService wiring tests: start/reload must not report connected
// until real-site validation passes. Native channel and the clash_api
// probe are mocked; nodes/subscriptions are fabricated.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/local_services/connection_validator.dart';
import 'package:karing/app/local_services/vpn_service.dart';
import 'package:karing/app/modules/server_manager.dart';
import 'package:karing/app/modules/setting_manager.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';
import 'package:path/path.dart' as path;
import 'package:vpn_service/desktop_core.dart';
import 'package:vpn_service/vpn_service.dart';

ProxyConfig node(String tag, String latency) {
  final config = ProxyConfig()
    ..tag = tag
    ..type = 'vless'
    ..groupid = 'sub-1'
    ..server = '$tag.example.com'
    ..serverport = 443
    ..latency = latency;
  config.raw = {
    'type': 'vless',
    'tag': tag,
    'server': '$tag.example.com',
    'server_port': 443,
    'uuid': '00000000-0000-4000-8000-000000000001',
  };
  return config;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late List<String> nativeCalls;
  String? nativeStartError;
  final states = <FlutterVpnServiceState>[];

  setUp(() async {
    // These tests mock the native channel; on a Linux/macOS host the
    // desktop child-process path would bypass the mock.
    DesktopCore.enabledOverride = false;
    tempDir = await Directory.systemTemp.createTemp('vpn-service-test-');
    nativeCalls = [];
    nativeStartError = null;
    states.clear();

    var nativeState = 'disconnected';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('vpn_service'), (
          call,
        ) async {
          nativeCalls.add(call.method);
          switch (call.method) {
            case 'start':
              if (nativeStartError == null) nativeState = 'connected';
              return nativeStartError;
            case 'reload':
              nativeState = 'connected';
              return null;
            case 'stop':
              nativeState = 'disconnected';
              return null;
            case 'getState':
              return nativeState;
            default:
              return null;
          }
        });

    VPNService.resetForTest();
    VPNService.onEventStateChanged.add((state, _) async => states.add(state));
    VPNService.ruleSetBaseDirOverride = path.join(tempDir.path, 'rulesets');
    VPNService.validationOptionsOverride = const ValidationOptions(
      perProbeTimeout: Duration(seconds: 1),
      coreReadyRetries: 0,
    );

    ServerManager.getConfig().items = [
      ServerConfigGroupItem()
        ..groupid = 'sub-1'
        ..enable = true
        ..servers = [node('node-a', '100'), node('node-b', '200')],
    ];
    ServerManager.getDiversionGroupConfig().clear();
    ServerManager.getUse().clear();
    SettingManager.reset();
    SingboxConfigBuilder.settings = SingboxBuilderSettings();
  });

  tearDown(() async {
    DesktopCore.enabledOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('vpn_service'), null);
    VPNService.resetForTest();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<String> setServer(ProxyConfig current) async {
    final savePath = path.join(tempDir.path, 'core.json');
    final error = await VPNService.setServer(
      current,
      VPNServiceSetServerOptions(),
      SingboxExportType.karing,
      null,
      'test-secret',
      savePath,
    );
    expect(error, isNull, reason: error?.message);
    return savePath;
  }

  ProxyConfig urltestSelection() => ProxyConfig()
    ..tag = kOutboundTagUrltest
    ..type = kOutboundTypeUrltest
    ..groupid = ServerManager.getUrltestGroupId();

  void scriptProbe(Map<String, ProbeResult> results) {
    VPNService.validationProbeOverride = (tag, url, timeout) async {
      final result = results[tag];
      if (result == null) {
        return ProbeResult.failure(tag, url, 'i/o timeout');
      }
      return ProbeResult(
        tag: tag,
        targetUrl: url,
        ok: result.ok,
        delayMs: result.delayMs,
        category: result.category,
        detail: result.detail,
      );
    };
  }

  test('auto: connected only after real-site probe passes', () async {
    await setServer(urltestSelection());
    VPNService.validationCurrentPickOverride = (_) async => 'node-a';
    final probedTargets = <String>[];
    VPNService.validationProbeOverride = (tag, url, timeout) async {
      probedTargets.add(url);
      return ProbeResult.success(tag, url, 111);
    };

    final error = await VPNService.start(const Duration(seconds: 5));

    expect(error, isNull);
    expect(await VPNService.getState(), FlutterVpnServiceState.connected);
    // Default urlTest setting is generate_204; validation must probe
    // the real site instead.
    expect(probedTargets, [kRealSiteUrlTestUrl]);
    expect(nativeCalls, contains('start'));
    expect(nativeCalls, isNot(contains('reload')));
    expect(states.last, FlutterVpnServiceState.connected);
  });

  test(
    'auto: dead current pick switches via selector, NO core reload',
    () async {
      final savePath = await setServer(urltestSelection());
      final switched = <String>[];
      VPNService.selectorSwitchOverride = (tag) async {
        switched.add(tag);
        return null;
      };
      VPNService.validationCurrentPickOverride = (_) async => 'node-a';
      scriptProbe({
        'node-a': ProbeResult.failure('node-a', '', 'i/o timeout'),
        'node-b': ProbeResult.success('node-b', '', 222),
      });

      final error = await VPNService.start(const Duration(seconds: 5));

      expect(error, isNull);
      expect(await VPNService.getState(), FlutterVpnServiceState.connected);
      expect(VPNService.lastValidationOutcome?.validatedTag, 'node-b');
      expect(VPNService.lastValidationOutcome?.pinned, isTrue);
      // Candidate switching is a clash_api selector PUT: the core is
      // NOT reloaded/restarted, config on disk is untouched, and the
      // user's auto selection is preserved.
      expect(switched, ['node-b']);
      expect(nativeCalls, isNot(contains('reload')));
      expect(VPNService.getCurrent().tag, kOutboundTagUrltest);
      expect(
        VPNService.selectorSwitchLog.join(),
        contains('easylink-select -> node-b'),
      );
      final config =
          jsonDecode(await File(savePath).readAsString())
              as Map<String, dynamic>;
      final selector =
          (config['outbounds'] as List).firstWhere(
                (o) => o['type'] == 'selector',
              )
              as Map;
      expect(selector['tag'], kOutboundTagSelector);
      expect(selector['default'], kOutboundTagUrltest);
      expect(
        selector['outbounds'],
        containsAll([kOutboundTagUrltest, 'node-a', 'node-b']),
      );
      expect((config['route'] as Map)['final'], kOutboundTagSelector);
      // urltest group keeps all members (no pin-restriction).
      final urltest =
          (config['outbounds'] as List).firstWhere(
                (o) => o['type'] == 'urltest',
              )
              as Map;
      expect(urltest['outbounds'], containsAll(['node-a', 'node-b']));
    },
  );

  test(
    'manual node failure: no switch, classified, unverified not stopped',
    () async {
      await setServer(node('node-a', '100'));
      scriptProbe({
        'node-a': ProbeResult.failure(
          'node-a',
          '',
          'lookup www.youtube.com: no such host',
        ),
        'node-b': ProbeResult.success('node-b', '', 100),
      });

      final error = await VPNService.start(const Duration(seconds: 5));

      expect(error, isNotNull);
      expect(error!.message, contains('DNS'));
      expect(error.message, contains('未擅自换节点'));
      expect(error.message, contains('未验证通过'));
      // Core keeps running but never as plain connected.
      expect(
        await VPNService.getState(),
        FlutterVpnServiceState.connectedUnverified,
      );
      expect(nativeCalls, isNot(contains('stop')));
      expect(nativeCalls, isNot(contains('reload')));
      expect(states, isNot(contains(FlutterVpnServiceState.connected)));
    },
  );

  test('auto all fail: classified error, never connected', () async {
    await setServer(urltestSelection());
    VPNService.validationCurrentPickOverride = (_) async => 'node-a';
    scriptProbe({
      'node-a': ProbeResult.failure('node-a', '', 'i/o timeout'),
      'node-b': ProbeResult.failure('node-b', '', 'i/o timeout'),
    });

    final error = await VPNService.start(const Duration(seconds: 5));

    expect(error, isNotNull);
    expect(error!.message, contains('连接超时'));
    expect(
      await VPNService.getState(),
      FlutterVpnServiceState.connectedUnverified,
    );
    expect(nativeCalls, isNot(contains('stop')));
    expect(states, isNot(contains(FlutterVpnServiceState.connected)));
  });

  test(
    'native start failure: core-not-running, no probe, disconnected',
    () async {
      await setServer(urltestSelection());
      nativeStartError = 'native core failed to start';
      var probed = false;
      VPNService.validationProbeOverride = (tag, url, timeout) async {
        probed = true;
        return ProbeResult.success(tag, url, 1);
      };

      final error = await VPNService.start(const Duration(seconds: 5));

      expect(error, isNotNull);
      expect(error!.message, contains('核心未启动'));
      expect(probed, isFalse);
      expect(await VPNService.getState(), FlutterVpnServiceState.disconnected);
    },
  );

  test('reload revalidates before showing connected again', () async {
    await setServer(urltestSelection());
    VPNService.validationCurrentPickOverride = (_) async => 'node-a';
    scriptProbe({'node-a': ProbeResult.success('node-a', '', 90)});
    expect(await VPNService.start(const Duration(seconds: 5)), isNull);
    expect(await VPNService.getState(), FlutterVpnServiceState.connected);

    // Node dies; a settings reload must not keep showing connected.
    scriptProbe({
      'node-a': ProbeResult.failure('node-a', '', 'i/o timeout'),
      'node-b': ProbeResult.failure('node-b', '', 'i/o timeout'),
    });
    final error = await VPNService.reload(const Duration(seconds: 5));
    expect(error, isNotNull);
    expect(
      await VPNService.getState(),
      FlutterVpnServiceState.connectedUnverified,
    );
  });

  test('setServer copies built-in .srs and references runtime path', () async {
    // Diversion rule referencing geosite:youtube (real bundled asset).
    final diversionItem = ServerDiversionGroupItem()
      ..groupid = ServerManager.getCustomGroupId()
      ..groups = [
        DiversionRulesGroup()
          ..groupid = ServerManager.getCustomGroupId()
          ..name = 'video'
          ..ruleSetBuildIn = ['geosite:youtube'],
      ];
    ServerManager.getDiversionGroupConfig().items = [diversionItem];
    ServerManager.getUse().diversionGroup = [
      DiversionGroupSetting()
        ..diversionGroupId = ServerManager.getCustomGroupId()
        ..diversionName = 'video'
        ..serverGroupId = ServerManager.getUrltestGroupId()
        ..serverName = kOutboundTagUrltest,
    ];

    final savePath = await setServer(urltestSelection());

    final copied = File(
      path.join(tempDir.path, 'rulesets', 'geosite', 'youtube.srs'),
    );
    expect(await copied.exists(), isTrue);
    expect(await copied.length(), greaterThan(0));

    final config =
        jsonDecode(await File(savePath).readAsString()) as Map<String, dynamic>;
    final route = config['route'] as Map<String, dynamic>;
    final ruleSet = route['rule_set'] as List;
    expect(ruleSet, hasLength(1));
    expect((ruleSet.single as Map)['path'], copied.path);
  });
}
