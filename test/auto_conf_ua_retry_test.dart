// Subscription download UA-retry + parse tolerance tests.
// All panel responses and nodes are fabricated.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/auto_conf_utils.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';

const _uuid = '11111111-2222-3333-4444-555555555555';
const _vless =
    'vless://$_uuid@example.com:443?encryption=none&security=tls'
    '&sni=example.com&type=tcp#Node1';
const _html =
    '<!DOCTYPE html><html><head><title>Login</title></head>'
    '<body>please sign in</body></html>';
const _clashYaml =
    '''
mixed-port: 7890
"proxies":
  - name: "YamlNode"
    type: vless
    server: example.com
    port: 443
    uuid: $_uuid
    tls: true
    servername: example.com
''';

RemoteContent _resp(
  String body, {
  int status = 200,
  String type = 'text/plain',
}) {
  return RemoteContent()
    ..text = body
    ..statusCode = status
    ..contentType = type;
}

void main() {
  group('UA retry download', () {
    test('candidate order: selected first, then fallbacks, deduped', () {
      final item = ServerConfigGroupItem()
        ..userAgentCompatibles = ['v2ray', 'custom-ua'];
      expect(AutoConfUtils.candidateUserAgents(item), [
        'v2ray',
        'custom-ua',
        'mihomo/1.19.28',
        'clash-verge',
        'ClashMeta',
        'sing-box 1.14.0',
        'karing/1.2.29',
      ]);
    });

    test(
      'HTML for first UA, Clash YAML for mihomo: imports + remembers UA',
      () async {
        final tried = <String>[];
        final item = ServerConfigGroupItem()..groupid = 'ua1';
        final error = await AutoConfUtils.tryConvert(
          'https://panel.example/sub',
          false,
          false,
          item,
          [],
          null,
          null,
          downloadOverride: (url, ua) async {
            tried.add(ua);
            // Panel only recognizes mihomo; everything else gets HTML.
            if (ua == 'mihomo/1.19.28') return _resp(_clashYaml);
            return _resp(_html, type: 'text/html');
          },
        );
        expect(error, isNull);
        expect(tried.first, 'mihomo/1.19.28');
        expect(item.servers, hasLength(1));
        expect(item.servers.single.tag, 'YamlNode');
        expect(item.userAgentCompatibles.first, 'mihomo/1.19.28');
        expect(item.type, SubscriptionLinkType.clash);
      },
    );

    test(
      'selected UA failing falls through to next, winner remembered first',
      () async {
        final tried = <String>[];
        final item = ServerConfigGroupItem()
          ..groupid = 'ua2'
          ..userAgentCompatibles = ['my-ua'];
        final error = await AutoConfUtils.tryConvert(
          'https://panel.example/sub',
          false,
          false,
          item,
          [],
          null,
          null,
          downloadOverride: (url, ua) async {
            tried.add(ua);
            if (ua == 'sing-box 1.14.0') {
              return _resp(base64.encode(utf8.encode(_vless)));
            }
            if (ua == 'my-ua') return _resp('forbidden', status: 403);
            return _resp(_html, type: 'text/html');
          },
        );
        expect(error, isNull);
        expect(tried, [
          'my-ua',
          'mihomo/1.19.28',
          'clash-verge',
          'ClashMeta',
          'sing-box 1.14.0',
        ]);
        expect(item.servers, hasLength(1));
        expect(item.userAgentCompatibles, ['sing-box 1.14.0', 'my-ua']);
      },
    );

    test('all UAs fail: diagnostics list attempts, no token leakage', () async {
      const secret = 'SECRETTOKEN0123456789abcdef0123456789';
      final item = ServerConfigGroupItem()..groupid = 'ua3';
      final error = await AutoConfUtils.tryConvert(
        'https://panel.example/sub?token=$secret',
        false,
        false,
        item,
        [],
        null,
        null,
        downloadOverride: (url, ua) async {
          if (ua == 'v2ray') {
            throw Exception('connect failed for $url');
          }
          return _resp(
            '<html><body>denied $secret</body></html>',
            status: ua == 'karing/1.2.29' ? 403 : 200,
            type: 'text/html',
          );
        },
      );
      expect(error, isNotNull);
      final message = error!.message;
      expect(message, contains('mihomo/1.19.28'));
      expect(message, contains('HTTP 403'));
      expect(message, contains('text/html'));
      expect(message, isNot(contains(secret)));
      expect(item.servers, isEmpty);
    });
  });

  group('parse tolerance', () {
    test('HTML page is reported in plain words', () {
      expect(
        () => ProxyConfUtils.parseContent(_html),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('网页'),
          ),
        ),
      );
    });

    test('BOM + base64 urlsafe, no padding, with newlines', () {
      final raw = base64Url.encode(utf8.encode('$_vless\n$_vless'));
      final noPad = raw.replaceAll('=', '');
      final wrapped =
          '\uFEFF  ${noPad.substring(0, 20)}\n${noPad.substring(20)}  ';
      final result = ProxyConfUtils.parseContent(wrapped);
      expect(result.servers, hasLength(2));
    });

    test('Clash YAML with quoted proxies key not on first line', () {
      final result = ProxyConfUtils.parseContent(_clashYaml);
      expect(result.detectedType, SubscriptionLinkType.clash);
      expect(result.servers.single.tag, 'YamlNode');
    });

    test('Clash YAML with only proxy-providers errors clearly', () {
      const yaml = '''
proxy-providers:
  provider1:
    type: http
    url: "https://panel.example/provider"
    path: ./provider1.yaml
proxy-groups:
  - name: PROXY
    type: select
    use: [provider1]
''';
      expect(
        () => ProxyConfUtils.parseContent(yaml),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('proxy-providers'),
          ),
        ),
      );
    });
  });
}
