// Clash YAML vless transport variants: every transport a panel can
// emit must either map to a real sing-box transport or be rejected
// at import with a counted issue — never imported as a plain-TCP
// outbound that can never dial. All nodes are fabricated.
import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';

const _uuid = '11111111-2222-3333-4444-555555555555';

String _yaml(String proxyBody) =>
    '''
proxies:
$proxyBody
rules:
  - MATCH,DIRECT
''';

void main() {
  group('clash yaml transport variants', () {
    test('ws explicit network', () {
      final result = ProxyConfUtils.parseContent(
        _yaml('''
  - name: ws-node
    type: vless
    server: cdn.example.net
    port: 443
    uuid: $_uuid
    tls: true
    servername: cdn.example.net
    network: ws
    ws-opts:
      path: /ws
      headers:
        Host: cdn.example.net
'''),
      );
      expect(result.servers, hasLength(1));
      final raw = result.servers.single.raw;
      expect((raw['transport'] as Map)['type'], 'ws');
      expect((raw['tls'] as Map)['enabled'], true);
    });

    test('ws inferred from ws-opts when network omitted', () {
      final result = ProxyConfUtils.parseContent(
        _yaml('''
  - name: ws-inferred
    type: vless
    server: cdn.example.net
    port: 443
    uuid: $_uuid
    servername: cdn.example.net
    ws-opts:
      path: /ws
      headers:
        Host: cdn.example.net
'''),
      );
      expect(result.servers, hasLength(1));
      final raw = result.servers.single.raw;
      expect((raw['transport'] as Map)['type'], 'ws');
      // tls inferred from servername presence
      expect((raw['tls'] as Map)['enabled'], true);
      expect((raw['tls'] as Map)['server_name'], 'cdn.example.net');
    });

    test('grpc / h2 / httpupgrade variants', () {
      final result = ProxyConfUtils.parseContent(
        _yaml('''
  - name: grpc-node
    type: vless
    server: grpc.example.org
    port: 443
    uuid: $_uuid
    tls: true
    network: grpc
    grpc-opts:
      grpc-service-name: GunService
  - name: h2-node
    type: vless
    server: h2.example.org
    port: 443
    uuid: $_uuid
    tls: true
    network: h2
    h2-opts:
      host: h2.example.org
      path: /h2
  - name: upgrade-node
    type: vless
    server: up.example.org
    port: 443
    uuid: $_uuid
    tls: true
    network: httpupgrade
    ws-opts:
      path: /up
      headers:
        Host: up.example.org
'''),
      );
      expect(result.servers, hasLength(3));
      final byTag = {for (final s in result.servers) s.tag: s.raw};
      expect((byTag['grpc-node']!['transport'] as Map)['type'], 'grpc');
      expect(
        (byTag['grpc-node']!['transport'] as Map)['service_name'],
        'GunService',
      );
      expect((byTag['h2-node']!['transport'] as Map)['type'], 'http');
      expect((byTag['h2-node']!['transport'] as Map)['host'], [
        'h2.example.org',
      ]);
      expect(
        (byTag['upgrade-node']!['transport'] as Map)['type'],
        'httpupgrade',
      );
    });

    test('xhttp rejected at import with counted issue, not in list', () {
      final result = ProxyConfUtils.parseContent(
        _yaml('''
  - name: xhttp-node
    type: vless
    server: x.example.org
    port: 443
    uuid: $_uuid
    tls: true
    network: xhttp
    xhttp-opts:
      path: /x
  - name: ws-ok
    type: vless
    server: cdn.example.net
    port: 443
    uuid: $_uuid
    tls: true
    network: ws
    ws-opts:
      path: /ws
'''),
      );
      expect(result.servers.map((s) => s.tag), ['ws-ok']);
      expect(result.issues.hasIssues, true);
      expect(result.issues.summary(), contains('xhttp'));
    });

    test('xhttp inferred from xhttp-opts when network omitted', () {
      final result = ProxyConfUtils.parseContent(
        _yaml('''
  - name: xhttp-inferred
    type: vless
    server: x.example.org
    port: 443
    uuid: $_uuid
    tls: true
    xhttp-opts:
      path: /x
  - name: ws-ok
    type: vless
    server: cdn.example.net
    port: 443
    uuid: $_uuid
    tls: true
    network: ws
    ws-opts:
      path: /ws
'''),
      );
      expect(result.servers.map((s) => s.tag), ['ws-ok']);
      expect(result.issues.summary(), contains('xhttp'));
    });
  });

  test('legacy ws-path/ws-headers and fast-open shapes', () {
    final result = ProxyConfUtils.parseContent(
      _yaml("""
  - name: legacy-ws
    type: vless
    server: cdn.example.net
    port: 443
    uuid: $_uuid
    tls: true
    ws-path: /legacy
    ws-headers:
      Host: cdn.example.net
  - name: fast-open
    type: vless
    server: up.example.org
    port: 443
    uuid: $_uuid
    tls: true
    network: ws
    ws-opts:
      path: /up
      v2ray-http-upgrade-fast-open: true
      headers:
        Host: up.example.org
  - name: early-data
    type: vless
    server: ed.example.org
    port: 443
    uuid: $_uuid
    tls: true
    network: ws
    ws-opts:
      path: /ed
      max-early-data: 2048
"""),
    );
    final byTag = {for (final s in result.servers) s.tag: s.raw};
    expect((byTag['legacy-ws']!['transport'] as Map)['type'], 'ws');
    expect((byTag['legacy-ws']!['transport'] as Map)['path'], '/legacy');
    expect((byTag['fast-open']!['transport'] as Map)['type'], 'httpupgrade');
    expect(
      (byTag['early-data']!['transport'] as Map)['early_data_header_name'],
      'Sec-WebSocket-Protocol',
    );
  });

  test('shadow-tls wrapper rejected explicitly, not stripped', () {
    final result = ProxyConfUtils.parseContent(
      _yaml("""
  - name: wrapped
    type: vless
    server: w.example.org
    port: 443
    uuid: $_uuid
    tls: true
    shadow-tls-opts:
      version: 3
      password: x
  - name: ws-ok
    type: vless
    server: cdn.example.net
    port: 443
    uuid: $_uuid
    tls: true
    network: ws
    ws-opts:
      path: /ws
"""),
    );
    expect(result.servers.map((s) => s.tag), ['ws-ok']);
    expect(result.issues.summary(), contains('shadow-tls'));
  });

  group('dns primary server', () {
    test('resolver/direct primary is not local-only', () {
      final settings = SingboxConfigBuilder.settings;
      final oldResolver = settings.resolverDns;
      final oldDirect = settings.directDns;
      final oldProxy = settings.proxyDns;
      addTearDown(() {
        settings.resolverDns = oldResolver;
        settings.directDns = oldDirect;
        settings.proxyDns = oldProxy;
      });
      settings.resolverDns = [
        'local',
        'https://1.1.1.1/dns-query',
        'udp://223.6.6.6',
      ];
      settings.directDns = ['local', 'udp://8.8.8.8', 'udp://223.6.6.6'];
      settings.proxyDns = ['https://1.1.1.1/dns-query'];
      final dns = SingboxConfigBuilder.dns(
        true,
        SingboxExportType.karing,
        'urltest',
        null,
      );
      expect(dns.error, isNull);
      final byTag = {
        for (final s in dns.data!.servers) (s as Map)['tag'].toString(): s,
      };
      // Official sing-box has no in-group DNS fallback: the group
      // tag must sit on a server that resolves by itself, preferring
      // plain UDP over local/DoH.
      expect(byTag['dns-resolver']!['type'], 'udp');
      expect(byTag['dns-resolver']!['server'], '223.6.6.6');
      // direct group keeps list order (local first) so local-name
      // resolution is not broken.
      expect(byTag['dns-direct']!['type'], 'local');
    });
  });
}
