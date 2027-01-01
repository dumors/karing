// Model + subscription parsing tests. All nodes are fabricated.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/auto_conf_utils.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/singbox_json_utils.dart';

const _uuid = '11111111-2222-3333-4444-555555555555';
const _vlessReality =
    'vless://$_uuid@example.com:443?encryption=none&security=reality'
    '&sni=www.example.com&fp=chrome&pbk=TESTPUBLICKEY0123456789abcdef'
    '&sid=ab12&flow=xtls-rprx-vision&type=tcp#Reality%20Node';
const _vlessWs =
    'vless://$_uuid@cdn.example.net:8443?security=tls&sni=cdn.example.net'
    '&type=ws&host=cdn.example.net&path=%2Fws-path&alpn=h2,http/1.1#WS Node';

void main() {
  group('vless link parsing', () {
    test('reality + vision flow', () {
      final node = ProxyConfUtils.parseShareLink(_vlessReality, groupid: 'g1');
      expect(node.type, 'vless');
      expect(node.tag, 'Reality Node');
      expect(node.server, 'example.com');
      expect(node.serverport, 443);
      expect(node.groupid, 'g1');
      expect(node.latency, isEmpty);
      expect(node.raw['uuid'], _uuid);
      expect(node.raw['flow'], 'xtls-rprx-vision');
      final tls = node.raw['tls'] as Map;
      expect(tls['enabled'], true);
      expect(tls['server_name'], 'www.example.com');
      expect((tls['utls'] as Map)['fingerprint'], 'chrome');
      final reality = tls['reality'] as Map;
      expect(reality['enabled'], true);
      expect(reality['public_key'], 'TESTPUBLICKEY0123456789abcdef');
      expect(reality['short_id'], 'ab12');
      expect(node.raw.containsKey('transport'), false);
    });

    test('tls + websocket transport', () {
      final node = ProxyConfUtils.parseShareLink(_vlessWs);
      expect(node.tag, 'WS Node');
      expect(node.serverport, 8443);
      final tls = node.raw['tls'] as Map;
      expect(tls['alpn'], ['h2', 'http/1.1']);
      final transport = node.raw['transport'] as Map;
      expect(transport['type'], 'ws');
      expect(transport['path'], '/ws-path');
      expect((transport['headers'] as Map)['Host'], 'cdn.example.net');
    });

    test('grpc transport', () {
      final node = ProxyConfUtils.parseShareLink(
        'vless://$_uuid@grpc.example.org:443?security=tls&type=grpc'
        '&serviceName=GunService#GRPC',
      );
      final transport = node.raw['transport'] as Map;
      expect(transport['type'], 'grpc');
      expect(transport['service_name'], 'GunService');
    });

    test('missing uuid / reality key / xhttp fail loudly', () {
      expect(
        () => ProxyConfUtils.parseShareLink('vless://@example.com:443#x'),
        throwsFormatException,
      );
      expect(
        () => ProxyConfUtils.parseShareLink(
          'vless://$_uuid@example.com:443?security=reality#x',
        ),
        throwsFormatException,
      );
      expect(
        () => ProxyConfUtils.parseShareLink(
          'vless://$_uuid@example.com:443?security=tls&type=xhttp#x',
        ),
        throwsFormatException,
      );
    });
  });

  group('subscription content', () {
    test('base64 subscription with two vless nodes', () {
      final content = base64.encode(utf8.encode('$_vlessReality\n$_vlessWs\n'));
      final result = ProxyConfUtils.parseContent(content, groupid: 'sub1');
      expect(result.detectedType, SubscriptionLinkType.v2ray);
      expect(result.servers, hasLength(2));
      expect(result.servers.map((s) => s.tag), ['Reality Node', 'WS Node']);
      expect(result.servers.every((s) => s.latency.isEmpty), true);
      expect(result.servers.every((s) => s.groupid == 'sub1'), true);
    });

    test('plain link list, duplicate tags renamed', () {
      final result = ProxyConfUtils.parseContent(
        '$_vlessReality\n$_vlessReality',
      );
      expect(result.servers.map((s) => s.tag), [
        'Reality Node',
        'Reality Node-2',
      ]);
    });

    test('unsupported protocol is explicit, not kept as usable', () {
      expect(
        () => ProxyConfUtils.parseShareLink(
          'snell://example.com:443?psk=secret#Snell',
        ),
        throwsFormatException,
      );
      // Mixed subscription: vless imports, snell reported in issues.
      final result = ProxyConfUtils.parseContent(
        '$_vlessReality\nsnell://example.com:443?psk=secret#Snell',
      );
      expect(result.servers, hasLength(1));
      expect(result.issues.unsupported.join(), contains('snell'));
      // All-unsupported subscription fails instead of importing empty.
      expect(
        () => ProxyConfUtils.parseContent('ssr://example.com:443#SSR'),
        throwsFormatException,
      );
    });

    test('clash yaml vless with reality-opts and rules', () {
      const yaml =
          '''
proxies:
  - name: Clash VLESS
    type: vless
    server: clash.example.com
    port: 443
    uuid: $_uuid
    flow: xtls-rprx-vision
    tls: true
    servername: www.example.com
    client-fingerprint: chrome
    reality-opts:
      public-key: TESTPUBLICKEY0123456789abcdef
      short-id: ab12
  - name: Old SSR
    type: ssr
    server: ssr.example.com
    port: 443
rules:
  - DOMAIN-SUFFIX,example.com,Clash VLESS
  - GEOIP,CN,DIRECT
  - MATCH,Clash VLESS
''';
      final result = ProxyConfUtils.parseContent(yaml, groupid: 'clash1');
      expect(result.detectedType, SubscriptionLinkType.clash);
      expect(result.servers, hasLength(1));
      final node = result.servers.single;
      expect(node.type, 'vless');
      expect(((node.raw['tls'] as Map)['reality'] as Map)['short_id'], 'ab12');
      expect(result.issues.unsupported.join(), contains('ssr'));
      expect(result.diversionGroups, isNotEmpty);
    });

    test('sing-box json outbounds, urltest and unsupported skipped', () {
      final content = jsonEncode({
        'outbounds': [
          {
            'type': 'vless',
            'tag': 'SB VLESS',
            'server': 'sb.example.com',
            'server_port': 443,
            'uuid': _uuid,
            'tls': {'enabled': true, 'server_name': 'sb.example.com'},
            'latency': '42',
          },
          {
            'type': 'urltest',
            'tag': 'auto',
            'outbounds': ['SB VLESS'],
          },
          {'type': 'mieru', 'tag': 'Mieru', 'server': 'm.example.com'},
          {'type': 'direct', 'tag': 'direct'},
        ],
      });
      final item = ServerConfigGroupItem()..groupid = 'sb1';
      final eu = TransExceptionAndUnsupport();
      final converted = SingboxJsonUtils.tryConvert(
        content,
        item,
        [],
        null,
        eu,
      );
      expect(converted.error, isNull);
      expect(item.servers, hasLength(1));
      // Persisted latency must not come back as current state.
      expect(item.servers.single.latency, isEmpty);
      expect(item.urltests.single.remark, 'auto');
      expect(eu.unsupported.join(), contains('mieru'));
    });
  });

  group('model round trips', () {
    test('ProxyConfig toJson/fromJson keeps raw, drops latency', () {
      final node = ProxyConfUtils.parseShareLink(_vlessReality, groupid: 'g1')
        ..latency = '88'
        ..outletip = '203.0.113.7';
      final restored = ProxyConfig()..fromJson(node.toJson());
      expect(restored.tag, node.tag);
      expect(restored.type, 'vless');
      expect(restored.server, 'example.com');
      expect(restored.serverport, 443);
      expect(restored.raw['uuid'], _uuid);
      expect(restored.outletip, '203.0.113.7');
      expect(restored.latency, isEmpty);
    });

    test('ServerConfigGroupItem round trip', () {
      final item = ServerConfigGroupItem()
        ..groupid = 'g1'
        ..remark = 'My Sub'
        ..type = SubscriptionLinkType.v2ray
        ..urlOrPath = 'https://example.com/sub'
        ..updateDuration = const Duration(hours: 12)
        ..proxyStrategy = ProxyStrategy.onlyDirect
        ..servers = [ProxyConfUtils.parseShareLink(_vlessWs, groupid: 'g1')]
        ..urltests = [
          ProxyUrltest()
            ..remark = 'fast'
            ..tags = ['WS Node'],
        ];
      final restored = ServerConfigGroupItem()..fromJson(item.toJson());
      expect(restored.remark, 'My Sub');
      expect(restored.type, SubscriptionLinkType.v2ray);
      expect(restored.isRemote(), true);
      expect(restored.updateDuration, const Duration(hours: 12));
      expect(restored.proxyStrategy, ProxyStrategy.onlyDirect);
      expect(restored.servers.single.tag, 'WS Node');
      expect(restored.urltests.single.tags, ['WS Node']);
      expect(restored.getByTag('WS Node'), isNotNull);
    });

    test('DiversionRulesGroup round trip incl. preset keys', () {
      final group = DiversionRulesGroup()
        ..name = 'YouTube'
        ..groupid = 'custom'
        ..ruleSetBuildIn = ['geosite:youtube']
        ..domainSuffix = ['youtube.com']
        ..port = [443]
        ..invert = ['domain_suffix'];
      final restored = DiversionRulesGroup()..fromJson(group.toJson());
      expect(restored.ruleSetBuildIn, ['geosite:youtube']);
      expect(restored.domainSuffix, ['youtube.com']);
      expect(restored.port, [443]);
      expect(restored.invert, ['domain_suffix']);

      final preset = DiversionRulesGroup()
        ..fromJson({
          'rule_set_build_in': ['geosite:youtube'],
          'package': ['com.google.android.youtube'],
          'outbound': 'currentSelected',
          'name': 'YouTube',
          'switch': false,
        });
      expect(preset.packageName, ['com.google.android.youtube']);
      expect(preset.outbound, 'currentSelected');
      expect(preset.enable, false);
    });
  });

  group('AutoConfUtils', () {
    test('pasted base64 content fills the group', () async {
      final item = ServerConfigGroupItem()
        ..groupid = 'auto1'
        ..remark = 'Pasted';
      final content = base64.encode(utf8.encode(_vlessReality));
      final error = await AutoConfUtils.tryConvert(
        content,
        false,
        false,
        item,
        [],
        null,
        null,
      );
      expect(error, isNull);
      expect(item.servers, hasLength(1));
      expect(item.type, SubscriptionLinkType.v2ray);
      expect(item.isRemote(), false);
    });

    test('garbage content returns an error, keeps no fake nodes', () async {
      final item = ServerConfigGroupItem()..groupid = 'auto2';
      final error = await AutoConfUtils.tryConvert(
        'this is not a subscription',
        false,
        false,
        item,
        [],
        null,
        null,
      );
      expect(error, isNotNull);
      expect(item.servers, isEmpty);
    });
  });
}
