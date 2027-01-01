// Generates the config used by tools/verify-core-start.sh to prove
// the generated config not only passes `sing-box check` but actually
// STARTS the official core. (Regression class: detour to the empty
// direct outbound passed check and failed at start on the phone.)
//
// Shape: default CN DNS lists (overlapping, as on the user's phone)
// + one synthetic vless node + mixed inbounds (TUN cannot start in
// CI/local shells; mixed exercises the same DNS/outbound/route
// start path). No real subscription data.
//
// When CORE_START_CONFIG_OUT is defined, the config JSON is written
// there for the shell script; the structural assertions always run.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';

void main() {
  test('generated config has no start-blocking detour', () {
    SingboxConfigBuilder.settings = SingboxBuilderSettings()
      ..clashSecret = 'test-secret'
      ..finalOutboundTag = kOutboundTagUrltest
      ..mixedRulePort = 13067
      ..mixedDirectPort = 13065
      ..mixedForwardPort = 13066
      ..controlPort = 13057
      ..ntpEnable = true
      // Default CN DNS lists: udp://223.6.6.6 and 1.1.1.1/8.8.8.8
      // appear in several groups at once.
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

    final node = ProxyConfig()
      ..tag = 'vless-test'
      ..type = 'vless'
      ..groupid = 'group-1'
      ..server = 'example.com'
      ..serverport = 443
      ..raw = {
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
            // Valid-format synthetic X25519 public key.
            'public_key': 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8',
            'short_id': 'abcd',
          },
          'utls': {'enabled': true, 'fingerprint': 'chrome'},
        },
      };
    final nodeOutbound = SingboxConfigBuilder.buildOutbound(node);

    final config = SingboxConfig();
    config.ntp = SingboxConfigBuilder.ntp();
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
    final outboundTags = {
      for (final o in decoded['outbounds'] as List) (o as Map)['tag'],
      for (final e in (decoded['endpoints'] as List? ?? []))
        (e as Map)['tag'],
    };

    // Recursive detour audit: nothing detours to the empty direct
    // outbound, and every detour reference exists.
    void audit(dynamic value, String path) {
      if (value is Map) {
        value.forEach((key, v) {
          if (key == 'detour' || key == 'download_detour') {
            expect(
              v,
              isNot(kOutboundTagDirect),
              reason: '$path.$key detours to empty direct outbound',
            );
            expect(
              outboundTags,
              contains(v),
              reason: '$path.$key references unknown outbound $v',
            );
          }
          audit(v, '$path.$key');
        });
      } else if (value is List) {
        for (var i = 0; i < value.length; i++) {
          audit(value[i], '$path[$i]');
        }
      }
    }

    audit(decoded, 'config');

    const outPath = String.fromEnvironment('CORE_START_CONFIG_OUT');
    if (outPath.isNotEmpty) {
      File(outPath).writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(decoded),
      );
    }
  });
}
