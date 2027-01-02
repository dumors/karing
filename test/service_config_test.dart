// End-to-end config generation with synthetic samples: service
// groups + exit pool -> sing-box config JSON. The rig script
// (tools/verify-service-groups.sh) starts the official core with
// the file this test writes when SERVICE_RIG_DIR is set, and checks
// each group's real exit through the mixed inbound.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/exit_pool.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/service_groups.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';
import 'package:tuple/tuple.dart';

import 'exit_pool_test.dart' show sampleOvpn;

ProxyConfig node(String tag, String type, Map<String, dynamic> raw) {
  return ProxyConfig()
    ..tag = tag
    ..type = type
    ..server = raw['server']?.toString() ?? ''
    ..serverport = (raw['server_port'] as num?)?.toInt() ?? 0
    ..raw = raw;
}

void main() {
  test('service groups + exit pool generate a valid config', () {
    // Synthetic exits: direct-like socks nodes are replaced by
    // direct/block in the rig; here we assert generation shape.
    final subs = [
      node('jp-fast', 'socks', {
        'type': 'socks',
        'tag': 'jp-fast',
        'server': '127.0.0.1',
        'server_port': 11080,
      }),
      node('us-slow', 'socks', {
        'type': 'socks',
        'tag': 'us-slow',
        'server': '127.0.0.1',
        'server_port': 11081,
      }),
    ];
    final proton = importProtonConfig(
      sampleOvpn(),
      tag: 'proton-nl',
      fileName: 'proton-nl.ovpn',
      username: 'u',
      password: 'p',
    );
    final warpDevice = WarpDevice(
      privateKey: '0G0H5Avf1E76jKVMcIfFHMAjjPXF09R1wt0J60QkKX0=',
      reserved: const [1, 2, 3],
      ipv4: '172.16.0.2',
      ipv6: '',
      serverPublicKey: 'hy+5yzVxTWsjnn6Pdb+Cl5Rm46cBLFPN+kkBckVhAGk=',
      deviceId: 'dev',
      token: 'tok',
      registeredAt: DateTime(2027, 1, 2),
    );
    final pool = ExitPoolConfig()
      ..protonExits = [proton]
      ..warpFree = warpDevice
      ..warpFreeEnabled = true
      ..homeEnabled = true
      ..homeSlots = [
        HomeExitSlot(
          tag: 'home-1',
          country: 'JP',
          server: '203.0.113.1',
          endpoint: parseOvpn(
            sampleOvpn(proto: 'tcp', remote: '203.0.113.1'),
            tag: 'home-1',
            username: 'vpn',
            password: 'vpn',
            detour: 'urltest',
            tcpOnly: true,
          )!,
        ),
      ];

    final exits = <ExitCandidate>[
      const ExitCandidate(
        tag: 'jp-fast',
        kind: ExitKind.subscription,
        label: 'jp-fast',
        region: 'JP',
        latencyMs: 219,
      ),
      const ExitCandidate(
        tag: 'us-slow',
        kind: ExitKind.subscription,
        label: 'us-slow',
        region: 'US',
        latencyMs: 548,
      ),
      for (final exit in pool.enabledExits()) exit.candidate,
    ];
    final plan = planServiceGroups(defaultServiceGroups(), exits);

    final settings = SingboxConfigBuilder.settings = SingboxBuilderSettings()
      ..servicePlan = plan
      ..urltestMembers = pickUrltestMembers(exits, currentTag: 'jp-fast')
      ..finalOutboundTag = 'urltest'
      ..tunEnable = false;
    expect(settings.urltestMembers.length, lessThanOrEqualTo(40));

    final allOutbounds = <dynamic>[
      for (final server in subs) SingboxConfigBuilder.buildOutbound(server),
      for (final exit in pool.enabledExits()) exit.endpoint,
    ];
    final outbounds = SingboxConfigBuilder.outbounds(
      'urltest',
      exits.map((e) => e.tag).toSet(),
      {},
      {'type': 'urltest', 'tag': 'urltest', 'outbounds': <String>[]},
      allOutbounds,
      null,
      {},
      [],
      null,
      null,
      SingboxExportType.karing,
    );
    expect(outbounds.error, isNull, reason: '${outbounds.error}');
    final outboundList = outbounds.data!;
    final endpoints = SingboxConfigBuilder.endpoints(outboundList);

    // urltest slimmed to subscription subset only.
    final urltest =
        outboundList.firstWhere((o) => o is Map && o['tag'] == 'urltest')
            as Map;
    expect(urltest['outbounds'], ['jp-fast', 'us-slow']);
    expect(urltest['interval'], '10m');

    // Service selectors exist with proton/home/warp members.
    final copilot =
        outboundList.firstWhere((o) => o is Map && o['tag'] == 'svc-copilot')
            as Map;
    expect(copilot['outbounds'], containsAll(['proton-nl', 'home-1']));
    expect(copilot['default'], 'proton-nl');

    // Endpoints: proton + home openvpn, 36 warp wireguard.
    expect(
      endpoints.where((e) => (e as Map)['type'] == 'openvpn-client').length,
      2,
    );
    expect(
      endpoints.where((e) => (e as Map)['type'] == 'wireguard').length,
      36,
    );

    // Route: service rules before a CN-direct diversion rule.
    final cnGroup = DiversionRulesGroup()
      ..name = 'cn'
      ..groupid = 'cn'
      ..domainSuffix = ['example.cn'];
    final direct = ProxyConfig()
      ..tag = 'direct'
      ..type = 'direct';
    final route = SingboxConfigBuilder.route(
      '',
      '',
      '',
      '',
      null,
      null,
      null,
      false,
      allOutbounds,
      {},
      null,
      [Tuple3(cnGroup, direct, const [])],
      const [],
      null,
      null,
      null,
      null,
      '',
      SingboxExportType.karing,
    );
    final ruleOutbounds = route.rules
        .whereType<Map>()
        .map((r) => r['outbound']?.toString())
        .toList();
    final youtubeIndex = ruleOutbounds.indexOf('svc-youtube');
    final cnIndex = ruleOutbounds.lastIndexOf('direct');
    expect(youtubeIndex, greaterThanOrEqualTo(0));
    expect(youtubeIndex, lessThan(cnIndex));
    expect(route.finalOutbound, 'urltest');

    // Every selector member / rule outbound resolves.
    final knownTags = <String>{
      for (final o in outboundList)
        if (o is Map) o['tag'].toString(),
      for (final e in endpoints) (e as Map)['tag'].toString(),
    };
    for (final o in outboundList.whereType<Map>()) {
      if (o['type'] == 'selector' || o['type'] == 'urltest') {
        for (final member in o['outbounds'] as List) {
          expect(knownTags, contains(member), reason: '${o['tag']}->$member');
        }
      }
    }

    // Rig handoff: write a runnable config when asked.
    final rigDir = Platform.environment['SERVICE_RIG_DIR'];
    if (rigDir != null && rigDir.isNotEmpty) {
      final config = {
        'log': {'level': 'info', 'timestamp': true},
        'dns': {
          'servers': [
            {
              'type': 'hosts',
              'tag': 'dns-hosts',
              'predefined': {
                'youtube.com': ['127.0.0.1'],
                'copilot.microsoft.com': ['127.0.0.1'],
                'eporner.com': ['127.0.0.1'],
              },
            },
          ],
          'final': 'dns-hosts',
        },
        'inbounds': [
          {
            'type': 'mixed',
            'tag': 'mixed-in',
            'listen': '127.0.0.1',
            'listen_port': 13067,
          },
        ],
        'outbounds': outboundList,
        'endpoints': endpoints,
        'route': {
          'rules': route.rules,
          'final': 'urltest',
          'auto_detect_interface': true,
          'default_domain_resolver': 'dns-hosts',
        },
        'experimental': {
          'clash_api': {
            'external_controller': '127.0.0.1:13059',
            'secret': 'test-secret',
          },
        },
      };
      Directory(rigDir).createSync(recursive: true);
      File(
        '$rigDir/config.json',
      ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(config));
    }
  });

  test('MASQUE socks outbound joins YouTube selector, never urltest', () {
    final pool = ExitPoolConfig()
      ..masqueEnabled = true
      ..masqueUseTeam = true
      ..masqueTeamRegistered = true;
    // No live usque port -> honestly absent.
    expect(pool.enabledExits(), isEmpty);
    final masque = pool.enabledExits(masquePort: 19080).single;
    expect(masque.candidate.tag, kMasqueTag);
    expect(masque.candidate.kind, ExitKind.warpMasque);
    expect(masque.candidate.label, 'MASQUE（团队）');
    expect(masque.endpoint, {
      'type': 'socks',
      'tag': 'warp-masque',
      'server': '127.0.0.1',
      'server_port': 19080,
      'version': '5',
    });

    final exits = <ExitCandidate>[
      const ExitCandidate(
        tag: 'jp-fast',
        kind: ExitKind.subscription,
        label: 'jp-fast',
        region: 'JP',
        latencyMs: 219,
      ),
      masque.candidate,
    ];
    final plan = planServiceGroups(defaultServiceGroups(), exits);
    SingboxConfigBuilder.settings = SingboxBuilderSettings()
      ..servicePlan = plan
      ..urltestMembers = pickUrltestMembers(exits, currentTag: 'jp-fast')
      ..finalOutboundTag = 'urltest'
      ..tunEnable = false;
    final outbounds = SingboxConfigBuilder.outbounds(
      'urltest',
      exits.map((e) => e.tag).toSet(),
      {},
      {'type': 'urltest', 'tag': 'urltest', 'outbounds': <String>[]},
      [
        {
          'type': 'socks',
          'tag': 'jp-fast',
          'server': '127.0.0.1',
          'server_port': 11080,
        },
        masque.endpoint,
      ],
      null,
      {},
      [],
      null,
      null,
      SingboxExportType.karing,
    );
    expect(outbounds.error, isNull, reason: '${outbounds.error}');
    final list = outbounds.data!;
    final urltest =
        list.firstWhere((o) => o is Map && o['tag'] == 'urltest') as Map;
    expect(urltest['outbounds'], isNot(contains('warp-masque')));
    final youtube =
        list.firstWhere((o) => o is Map && o['tag'] == 'svc-youtube') as Map;
    expect(youtube['outbounds'], contains('warp-masque'));
    // Unmeasured MASQUE is not the YouTube default.
    expect(youtube['default'], 'jp-fast');

    // Settings round-trip keeps MASQUE flags.
    final restored = ExitPoolConfig.fromJson(pool.toJson());
    expect(restored.masqueEnabled, isTrue);
    expect(restored.masqueUseTeam, isTrue);
    expect(restored.masqueTeamRegistered, isTrue);
  });
}
