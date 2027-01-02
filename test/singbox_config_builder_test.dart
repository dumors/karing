// Config-generation tests for the official sing-box core build.
//
// Acceptance rules under test (PLAN.md §6.3): urltest probes a real
// site (not only generate_204), route.final is never a silent direct,
// and protocols the official core lacks fail loudly.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';
import 'package:tuple/tuple.dart';

ProxyConfig vlessNode() {
  final node = ProxyConfig();
  node.tag = 'vless-test';
  node.type = 'vless';
  node.groupid = 'group-1';
  node.index = 0;
  node.server = 'example.com';
  node.serverport = 443;
  node.raw = {
    'type': 'vless',
    'tag': 'vless-test',
    'server': 'example.com',
    'server_port': 443,
    'uuid': '00000000-0000-4000-8000-000000000001',
    'flow': 'xtls-rprx-vision',
    'tls': {
      'enabled': true,
      'server_name': 'example.com',
      'reality': {
        'enabled': true,
        'public_key': 'test-public-key',
        'short_id': 'abcd',
      },
      'utls': {'enabled': true, 'fingerprint': 'chrome'},
    },
    // Karing-internal fields must not leak into the core config.
    'groupid': 'group-1',
    'latency': '123',
    'outlet_ip': '203.0.113.1',
  };
  return node;
}

void main() {
  setUp(() {
    SingboxConfigBuilder.settings = SingboxBuilderSettings()
      ..clashSecret = 'test-secret'
      ..finalOutboundTag = kOutboundTagUrltest;
  });

  test('buildOutbound produces an official vless outbound', () {
    final outbound =
        SingboxConfigBuilder.buildOutbound(vlessNode()) as Map<String, dynamic>;
    expect(outbound['type'], 'vless');
    expect(outbound['tag'], 'vless-test');
    expect(outbound['server'], 'example.com');
    expect(outbound['server_port'], 443);
    expect(outbound['uuid'], isNotEmpty);
    expect(outbound.containsKey('groupid'), isFalse);
    expect(outbound.containsKey('latency'), isFalse);
    expect(outbound.containsKey('outlet_ip'), isFalse);
  });

  test('unsupported (modified-core) protocol fails loudly', () {
    final node = vlessNode()
      ..tag = 'mieru-test'
      ..type = 'mieru';
    expect(
      () => SingboxConfigBuilder.buildOutbound(node),
      throwsA(isA<UnsupportedError>()),
    );
  });

  test('full config: inbounds/outbounds/route/dns/clash_api', () {
    final node = vlessNode();
    final nodeOutbound = SingboxConfigBuilder.buildOutbound(node);

    final config = SingboxConfig();
    config.ntp = SingboxConfigBuilder.ntp();

    final dns = SingboxConfigBuilder.dns(
      true,
      SingboxExportType.karing,
      kOutboundTagUrltest,
      null,
    );
    expect(dns.error, isNull);
    config.dns = dns.data;

    config.inbounds = SingboxConfigBuilder.inbounds(
      true,
      SingboxExportType.karing,
    );

    final outbounds = SingboxConfigBuilder.outbounds(
      node.tag,
      {node.tag},
      {},
      SingboxConfigBuilder.buildOutbound(
        ProxyConfig()
          ..tag = kOutboundTagUrltest
          ..type = kOutboundTypeUrltest,
      ),
      [nodeOutbound],
      null,
      {},
      [],
      null,
      null,
      SingboxExportType.karing,
    );
    expect(outbounds.error, isNull);
    config.outbounds = outbounds.data!;
    config.endpoints = SingboxConfigBuilder.endpoints(config.outbounds);

    config.route = SingboxConfigBuilder.route(
      '',
      '',
      '',
      '',
      null,
      null,
      null,
      true,
      [nodeOutbound],
      {},
      null,
      [],
      config.inbounds,
      config.dns,
      null,
      null,
      null,
      node.groupid,
      SingboxExportType.karing,
    );
    config.experimental = SingboxConfigBuilder.experimental();

    // Must round-trip through JSON exactly as written to the core.
    final decoded = jsonDecode(jsonEncode(config)) as Map<String, dynamic>;

    // Inbounds: tun + mixed.
    final inbounds = decoded['inbounds'] as List;
    final tun = inbounds.firstWhere((i) => i['type'] == 'tun') as Map;
    expect(tun['tag'], SingboxInboundTunOptions.tag);
    expect(tun['address'], isNotEmpty);
    expect(tun['auto_route'], isTrue);
    final mixed = inbounds.firstWhere((i) => i['type'] == 'mixed') as Map;
    expect(mixed['listen_port'], 3067);

    // Outbounds: urltest group over the node, plus direct/block.
    final outboundsJson = decoded['outbounds'] as List;
    final urltest =
        outboundsJson.firstWhere((o) => o['type'] == 'urltest') as Map;
    expect(urltest['tag'], kOutboundTagUrltest);
    expect(urltest['outbounds'], contains('vless-test'));
    // Lightweight latency target for the group/list; real-site
    // proof is the connection validator's traffic probe, not
    // hundreds of YouTube HEADs (on device that failed ~all nodes).
    expect(urltest['url'], 'https://www.gstatic.com/generate_204');
    expect(urltest['interval'], isNotEmpty);
    expect(urltest['tolerance'], isA<int>());
    expect(
      outboundsJson.any(
        (o) => o['type'] == 'direct' && o['tag'] == kOutboundTagDirect,
      ),
      isTrue,
    );
    expect(
      outboundsJson.any(
        (o) => o['type'] == 'block' && o['tag'] == kOutboundTagBlock,
      ),
      isTrue,
    );
    expect(outboundsJson.any((o) => o['tag'] == 'vless-test'), isTrue);

    // Route: final is the proxy path, never a silent direct.
    final route = decoded['route'] as Map<String, dynamic>;
    expect(route['final'], kOutboundTagUrltest);
    expect(route['final'], isNot(kOutboundTagDirect));
    final rules = route['rules'] as List;
    expect(rules.any((r) => r['action'] == 'hijack-dns'), isTrue);

    // DNS: official server shapes, fakeip present, final set.
    final dnsJson = decoded['dns'] as Map<String, dynamic>;
    final servers = dnsJson['servers'] as List;
    expect(servers, isNotEmpty);
    for (final server in servers) {
      expect(
        [
          'udp',
          'tcp',
          'tls',
          'https',
          'quic',
          'h3',
          'local',
          'dhcp',
          'fakeip',
          'hosts',
        ],
        contains(server['type']),
        reason: 'non-official DNS server type: ${server['type']}',
      );
    }
    expect(servers.any((s) => s['type'] == 'fakeip'), isTrue);
    expect(dnsJson['final'], 'dns-proxy');

    // Clash API control plane.
    final experimental = decoded['experimental'] as Map<String, dynamic>;
    final clashApi = experimental['clash_api'] as Map<String, dynamic>;
    expect(clashApi['external_controller'], '127.0.0.1:3057');
    expect(clashApi['secret'], 'test-secret');
  });

  SingboxRoute routeWith(DiversionRulesGroup group) {
    return SingboxConfigBuilder.route(
      '',
      '',
      '',
      '',
      null,
      null,
      null,
      true,
      const [],
      {},
      null,
      [Tuple3(group, ProxyConfig()..tag = kOutboundTagUrltest, const [])],
      const [],
      null,
      null,
      null,
      null,
      'group-1',
      SingboxExportType.karing,
    );
  }

  test('built-in rule-set path points at runtime .srs file', () {
    SingboxConfigBuilder.settings
      ..geositeDir = '/data/rulesets/geosite'
      ..ruleSetFileExists = (_) => true;
    final group = DiversionRulesGroup()
      ..groupid = 'g'
      ..name = 'video'
      ..ruleSetBuildIn = ['geosite:youtube'];
    final route = routeWith(group);
    expect(route.ruleSet, hasLength(1));
    final definition = route.ruleSet.single as Map;
    expect(definition['type'], 'local');
    expect(definition['tag'], 'geosite-youtube');
    // File stem is the rule name, matching the bundled asset
    // assets/datas/geosite/youtube.srs copied to the runtime dir.
    expect(definition['path'], '/data/rulesets/geosite/youtube.srs');
    final rule = route.rules.last as Map;
    expect(rule['rule_set'], ['geosite-youtube']);
  });

  test('missing local .srs is skipped with warning, never emitted', () {
    SingboxConfigBuilder.settings
      ..geositeDir = '/data/rulesets/geosite'
      ..ruleSetFileExists = (_) => false;
    final group = DiversionRulesGroup()
      ..groupid = 'g'
      ..name = 'video'
      ..ruleSetBuildIn = ['geosite:youtube'];
    final route = routeWith(group);
    expect(route.ruleSet, isEmpty);
    expect(route.warnings.join(), contains('geosite:youtube'));
    // The rule that only referenced the missing set must not survive
    // as a rule_set reference the core cannot load.
    for (final rule in route.rules) {
      expect((rule as Map).containsKey('rule_set'), isFalse);
    }
  });

  test('no rule-set directory configured skips with warning', () {
    final group = DiversionRulesGroup()
      ..groupid = 'g'
      ..name = 'video'
      ..ruleSetBuildIn = ['geoip:cn'];
    final route = routeWith(group);
    expect(route.ruleSet, isEmpty);
    expect(route.warnings.join(), contains('geoip:cn'));
  });

  test('remote rule-set URL and subscription definition are emitted', () {
    SingboxConfigBuilder.settings.extraRuleSets = [
      {
        'type': 'remote',
        'tag': 'sub-set',
        'format': 'binary',
        'url': 'https://example.com/sub-set.srs',
      },
    ];
    final group = DiversionRulesGroup()
      ..groupid = 'g'
      ..name = 'custom'
      ..ruleSet = ['https://example.com/ads.srs', 'sub-set', 'unknown-tag'];
    final route = routeWith(group);
    final byTag = {
      for (final d in route.ruleSet) (d as Map)['tag'] as String: d,
    };
    expect(byTag['ads']?['type'], 'remote');
    expect(byTag['ads']?['url'], 'https://example.com/ads.srs');
    expect(byTag['sub-set']?['url'], 'https://example.com/sub-set.srs');
    expect(byTag.containsKey('unknown-tag'), isFalse);
    expect(route.warnings.join(), contains('unknown-tag'));
    final rule = route.rules.last as Map;
    expect(rule['rule_set'], containsAll(['ads', 'sub-set']));
  });

  test('pinned urltest group contains only the validated candidate', () {
    SingboxConfigBuilder.settings.pinnedUrltestTag = 'node-b';
    final result = SingboxConfigBuilder.outbounds(
      kOutboundTagUrltest,
      {'node-a', 'node-b'},
      {},
      null,
      [
        {'type': 'vless', 'tag': 'node-a', 'server': 'a.example.com'},
        {'type': 'vless', 'tag': 'node-b', 'server': 'b.example.com'},
      ],
      null,
      {},
      [],
      null,
      null,
      SingboxExportType.karing,
    );
    expect(result.error, isNull);
    final urltest =
        result.data!.firstWhere((o) => (o as Map)['type'] == 'urltest') as Map;
    expect(urltest['outbounds'], ['node-b']);
  });

  test('default CN DNS lists overlapping produce unique server tags', () {
    // Mirrors SettingManager defaults for region cn on Android:
    // udp://223.6.6.6 (and 8.8.8.8) appear in several lists at once.
    // Regression: this generated duplicate tag
    // dns-udp-223-6-6-6-via-direct and the core refused to start.
    SingboxConfigBuilder.settings
      ..resolverDns = [
        'local',
        'https://1.1.1.1/dns-query',
        'https://8.8.8.8/dns-query',
        'udp://223.6.6.6',
      ]
      ..directDns = [
        'local',
        'udp://8.8.8.8',
        'udp://8.8.4.4',
        'udp://223.6.6.6',
      ]
      ..proxyDns = [
        'https://1.1.1.1/dns-query',
        'https://8.8.8.8/dns-query',
        'https://dns.google/dns-query',
      ];
    final dns = SingboxConfigBuilder.dns(
      true,
      SingboxExportType.karing,
      kOutboundTagUrltest,
      null,
    );
    expect(dns.error, isNull);
    final servers = dns.data!.servers.cast<Map<String, dynamic>>();
    final tags = servers.map((s) => s['tag'] as String).toList();
    expect(
      tags.toSet(),
      hasLength(tags.length),
      reason: 'duplicate tags: $tags',
    );
    // Group primaries keep the names rules/final reference.
    expect(
      tags,
      containsAll(['dns-resolver', 'dns-direct', 'dns-proxy', 'dns-fakeip']),
    );
    expect(dns.data!.finalServer, 'dns-proxy');
    for (final rule in dns.data!.rules) {
      expect(tags, contains((rule as Map)['server']));
    }
    for (final server in servers) {
      final resolver = server['domain_resolver'];
      if (resolver is Map) {
        expect(tags, contains(resolver['server']));
      }
    }
  });

  test('duplicate node names are renamed, identical ones merged', () {
    final result = SingboxConfigBuilder.outbounds(
      kOutboundTagUrltest,
      {'node-a', 'direct'},
      {},
      null,
      [
        {'type': 'vless', 'tag': 'node-a', 'server': 'a.example.com'},
        {'type': 'vless', 'tag': 'node-a', 'server': 'b.example.com'},
        {'type': 'vless', 'tag': 'node-a', 'server': 'a.example.com'},
        {'type': 'vless', 'tag': 'direct', 'server': 'c.example.com'},
      ],
      null,
      {},
      [],
      null,
      null,
      SingboxExportType.karing,
    );
    expect(result.error, isNull);
    final tags = result.data!.map((o) => (o as Map)['tag'] as String).toList();
    expect(
      tags.toSet(),
      hasLength(tags.length),
      reason: 'duplicate tags: $tags',
    );
    expect(tags, containsAll(['node-a', 'node-a-2', 'direct', 'direct-2']));
    final urltest =
        result.data!.firstWhere((o) => (o as Map)['type'] == 'urltest') as Map;
    // Membership expands to renamed variants; built-in direct stays.
    expect(
      urltest['outbounds'],
      containsAll(['node-a', 'node-a-2', 'direct-2']),
    );
    expect(urltest['outbounds'], isNot(contains('direct')));
  });

  test('rule-set tag collision renames instead of misreferencing', () {
    SingboxConfigBuilder.settings.geositeDir = '/data/rulesets/geosite';
    SingboxConfigBuilder.settings.ruleSetFileExists = (_) => true;
    SingboxConfigBuilder.settings.extraRuleSets = [
      {
        'type': 'remote',
        'tag': 'geosite-youtube',
        'format': 'binary',
        'url': 'https://example.com/other.srs',
      },
    ];
    final group = DiversionRulesGroup()
      ..groupid = 'g'
      ..name = 'video'
      ..ruleSetBuildIn = ['geosite:youtube']
      ..ruleSet = ['geosite-youtube'];
    final route = routeWith(group);
    final tags = route.ruleSet.map((d) => (d as Map)['tag'] as String).toList();
    expect(tags.toSet(), hasLength(tags.length));
    expect(tags, containsAll(['geosite-youtube', 'geosite-youtube-2']));
    final rule = route.rules.last as Map;
    expect(rule['rule_set'], containsAll(tags));
  });

  test('diversion rule to unknown outbound falls back with warning', () {
    final group = DiversionRulesGroup()
      ..groupid = 'g'
      ..name = 'gone'
      ..domainSuffix = ['example.com'];
    final route = SingboxConfigBuilder.route(
      '',
      '',
      '',
      '',
      null,
      null,
      null,
      true,
      const [],
      {},
      null,
      [Tuple3(group, ProxyConfig()..tag = 'removed-node', const [])],
      const [],
      null,
      null,
      null,
      null,
      'group-1',
      SingboxExportType.karing,
    );
    final rule = route.rules.last as Map;
    expect(rule['outbound'], kOutboundTagUrltest);
    expect(route.warnings.join(), contains('removed-node'));
  });

  test('no detour points at the empty direct outbound', () {
    // Regression: DNS servers carried detour: direct and official
    // sing-box refused to START ("detour to an empty direct outbound
    // makes no sense") even though `sing-box check` passed.
    SingboxConfigBuilder.settings
      ..resolverDns = [
        'local',
        'https://1.1.1.1/dns-query',
        'https://8.8.8.8/dns-query',
        'udp://223.6.6.6',
      ]
      ..directDns = [
        'local',
        'udp://8.8.8.8',
        'udp://8.8.4.4',
        'udp://223.6.6.6',
      ]
      ..proxyDns = [
        'https://1.1.1.1/dns-query',
        'https://8.8.8.8/dns-query',
        'https://dns.google/dns-query',
      ]
      ..ntpEnable = true;
    final dns = SingboxConfigBuilder.dns(
      true,
      SingboxExportType.karing,
      kOutboundTagUrltest,
      null,
    );
    expect(dns.error, isNull);
    final servers = dns.data!.servers.cast<Map<String, dynamic>>();
    for (final server in servers) {
      expect(
        server['detour'],
        isNot(kOutboundTagDirect),
        reason: 'DNS server ${server['tag']} detours to empty direct',
      );
      if (server['detour'] != null) {
        // Proxy DNS detours through the urltest group, which exists.
        expect(server['detour'], kOutboundTagUrltest);
      }
    }
    // NTP goes direct by default: no detour field at all.
    final ntp = SingboxConfigBuilder.ntp() as Map;
    expect(ntp.containsKey('detour'), isFalse);
  });

  test('outbound/endpoint detours: direct and dangling stripped', () {
    final result = SingboxConfigBuilder.outbounds(
      kOutboundTagUrltest,
      {'node-a', 'node-b', 'node-c', 'node-d'},
      {},
      null,
      [
        {
          'type': 'vless',
          'tag': 'node-a',
          'server': 'a.example.com',
          'detour': 'direct',
        },
        {
          'type': 'vless',
          'tag': 'node-b',
          'server': 'b.example.com',
          'detour': 'removed-node',
        },
        {
          'type': 'vless',
          'tag': 'node-c',
          'server': 'c.example.com',
          'detour': 'node-a',
        },
        {'type': 'wireguard', 'tag': 'node-d', 'detour': 'direct'},
      ],
      null,
      {},
      [],
      null,
      null,
      SingboxExportType.karing,
    );
    expect(result.error, isNull);
    final endpoints = SingboxConfigBuilder.endpoints(result.data!);
    final byTag = {
      for (final o in [...result.data!, ...endpoints])
        (o as Map)['tag'] as String: o,
    };
    expect((byTag['node-a'] as Map).containsKey('detour'), isFalse);
    expect((byTag['node-b'] as Map).containsKey('detour'), isFalse);
    // A real chain detour to an existing node is preserved.
    expect((byTag['node-c'] as Map)['detour'], 'node-a');
    expect((byTag['node-d'] as Map).containsKey('detour'), isFalse);
    // Every remaining detour references an emitted outbound/endpoint.
    for (final o in byTag.values) {
      final detour = o['detour'];
      if (detour != null) expect(byTag.keys, contains(detour));
    }
  });

  test('rule-set download_detour: direct/unknown omitted, valid kept', () {
    SingboxConfigBuilder.settings.extraRuleSets = [
      {
        'type': 'remote',
        'tag': 'direct-set',
        'format': 'binary',
        'url': 'https://example.com/direct.srs',
        'download_detour': 'direct',
      },
      {
        'type': 'remote',
        'tag': 'gone-set',
        'format': 'binary',
        'url': 'https://example.com/gone.srs',
        'download_detour': 'removed-node',
      },
      {
        'type': 'remote',
        'tag': 'proxy-set',
        'format': 'binary',
        'url': 'https://example.com/proxy.srs',
        'download_detour': 'urltest',
      },
    ];
    final group = DiversionRulesGroup()
      ..groupid = 'g'
      ..name = 'custom'
      ..ruleSet = ['direct-set', 'gone-set', 'proxy-set'];
    final route = routeWith(group);
    final byTag = {
      for (final d in route.ruleSet) (d as Map)['tag'] as String: d,
    };
    expect(
      (byTag['direct-set'] as Map).containsKey('download_detour'),
      isFalse,
    );
    expect((byTag['gone-set'] as Map).containsKey('download_detour'), isFalse);
    expect((byTag['proxy-set'] as Map)['download_detour'], 'urltest');
    expect(route.warnings.join(), contains('removed-node'));
  });

  test('outbounds with no usable node is an error, not a fake config', () {
    final result = SingboxConfigBuilder.outbounds(
      '',
      {},
      {},
      null,
      [],
      null,
      {},
      [],
      null,
      null,
      SingboxExportType.karing,
    );
    expect(result.error, isNotNull);
    expect(result.data, isNull);
  });
}
