// Generates the client configs used by tools/verify-delay.sh to
// prove the whole path end to end with the official core:
// Clash YAML subscription (CF-style vless+ws nodes) -> parse ->
// generated sing-box config -> core starts -> clash_api delay
// succeeds -> real request through the mixed inbound succeeds.
//
// Two variants, both parsed from Clash YAML by our code (never
// hand-written client configs):
//  1. vless+ws+tls, SNI only in the WS Host header, h2 ALPN,
//     ?ed= in the path (the user's "电信优选" shape).
//  2. vless+ws plain (no TLS), Host header + ?ed= in the path.
//
// When DELAY_RIG_CONFIG_OUT / DELAY_RIG_PLAIN_OUT are defined, the
// config JSON is written there for the shell script; structural
// assertions always run.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';

Map<String, dynamic> _buildRigConfig({
  required String yaml,
  required int controlPort,
  required int mixedRulePort,
}) {
  SingboxConfigBuilder.settings = SingboxBuilderSettings()
    ..clashSecret = 'test-secret'
    ..finalOutboundTag = kOutboundTagUrltest
    ..mixedRulePort = mixedRulePort
    ..mixedDirectPort = mixedRulePort - 2
    ..mixedForwardPort = mixedRulePort - 1
    ..controlPort = controlPort
    ..resolverDns = [
      'local',
      'https://1.1.1.1/dns-query',
      'https://8.8.8.8/dns-query',
      'udp://223.6.6.6',
    ]
    ..directDns = ['local', 'udp://8.8.8.8', 'udp://8.8.4.4', 'udp://223.6.6.6']
    ..proxyDns = [
      'https://1.1.1.1/dns-query',
      'https://8.8.8.8/dns-query',
      'https://dns.google/dns-query',
    ];

  final node = ProxyConfUtils.parseContent(yaml, groupid: 'rig').servers.single;
  final nodeOutbound = SingboxConfigBuilder.buildOutbound(node);
  final config = SingboxConfig();
  final dns = SingboxConfigBuilder.dns(
    false,
    SingboxExportType.karing,
    kOutboundTagUrltest,
    null,
  );
  expect(dns.error, isNull);
  config.dns = dns.data;
  config.inbounds = SingboxConfigBuilder.inbounds(
    false,
    SingboxExportType.karing,
  );
  final outbounds = SingboxConfigBuilder.outbounds(
    node.tag,
    {node.tag},
    {},
    null,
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
    false,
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

  final decoded = jsonDecode(jsonEncode(config)) as Map<String, dynamic>;
  final tags = {
    for (final o in decoded['outbounds'] as List) (o as Map)['tag'],
  };
  expect(tags, containsAll([node.tag, 'direct', 'urltest']));
  // Keep the parsed node reachable for assertions by the caller.
  decoded['_rig_node'] = nodeOutbound;
  return decoded;
}

void _writeOut(String defineValue, Map<String, dynamic> config) {
  if (defineValue.isEmpty) return;
  final copy = Map<String, dynamic>.from(config)..remove('_rig_node');
  File(
    defineValue,
  ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(copy));
}

void main() {
  test('delay rig config: CF ws+tls node from Clash YAML', () {
    const yaml = '''
proxies:
  - name: "CF 节点 [rig]"
    type: vless
    server: 127.0.0.1
    port: 14443
    uuid: 00000000-0000-4000-8000-000000000001
    tls: true
    skip-cert-verify: true
    alpn: [h2, http/1.1]
    client-fingerprint: chrome
    network: ws
    ws-opts:
      path: "/ws?ed=2048"
      headers:
        Host: worker.example.com
''';
    final config = _buildRigConfig(
      yaml: yaml,
      controlPort: 13057,
      mixedRulePort: 13067,
    );
    final node = config['_rig_node'] as Map<String, dynamic>;
    // SNI filled from WS Host (sing-box does not fall back itself),
    // h2 stripped from ALPN (ws upgrade is HTTP/1.1), ?ed= extracted.
    expect((node['tls'] as Map)['server_name'], 'worker.example.com');
    expect((node['tls'] as Map)['alpn'], ['http/1.1']);
    expect((node['transport'] as Map)['path'], '/ws');
    expect((node['transport'] as Map)['max_early_data'], 2048);
    expect(
      ((node['transport'] as Map)['headers'] as Map)['Host'],
      'worker.example.com',
    );
    _writeOut(const String.fromEnvironment('DELAY_RIG_CONFIG_OUT'), config);
  });

  test('delay rig config: plain ws node from Clash YAML', () {
    const yaml = '''
proxies:
  - name: "CF plain [rig]"
    type: vless
    server: 127.0.0.1
    port: 14444
    uuid: 00000000-0000-4000-8000-000000000001
    network: ws
    ws-opts:
      path: "/ws?ed=2048"
      headers:
        Host: worker.example.com
''';
    final config = _buildRigConfig(
      yaml: yaml,
      controlPort: 13058,
      mixedRulePort: 13077,
    );
    final node = config['_rig_node'] as Map<String, dynamic>;
    expect(node.containsKey('tls'), isFalse);
    expect((node['transport'] as Map)['path'], '/ws');
    expect((node['transport'] as Map)['max_early_data'], 2048);
    expect(
      ((node['transport'] as Map)['headers'] as Map)['Host'],
      'worker.example.com',
    );
    _writeOut(const String.fromEnvironment('DELAY_RIG_PLAIN_OUT'), config);
  });
}
