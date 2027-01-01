// Config-generation tests for the official sing-box core build.
//
// Acceptance rules under test (PLAN.md §6.3): urltest probes a real
// site (not only generate_204), route.final is never a silent direct,
// and protocols the official core lacks fail loudly.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';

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
    // Real site, not a generate_204 connectivity probe.
    expect(urltest['url'], kRealSiteUrlTestUrl);
    expect(urltest['url'], isNot(contains('generate_204')));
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
        ['udp', 'tcp', 'tls', 'https', 'quic', 'h3', 'local', 'dhcp', 'fakeip'],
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
