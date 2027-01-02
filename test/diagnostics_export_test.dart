import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/diagnostics_export.dart';

void main() {
  test('summarizeConfig counts transports and never leaks secrets', () {
    final config = <String, dynamic>{
      'log': {'level': 'info'},
      'dns': {
        'final': 'dns-proxy',
        'strategy': 'ipv4_only',
        'servers': [
          {'tag': 'dns-resolver', 'type': 'udp', 'server': '223.6.6.6'},
          {
            'tag': 'dns-proxy',
            'type': 'https',
            'server': '1.1.1.1',
            'detour': 'urltest',
          },
        ],
        'rules': [
          {'outbound': 'any', 'server': 'dns-resolver'},
          {
            'query_type': ['A', 'AAAA'],
            'server': 'dns-fakeip',
          },
        ],
      },
      'inbounds': [
        {'type': 'tun', 'tag': 'tun_in'},
        {'type': 'mixed', 'tag': 'mixed-in', 'listen_port': 3067},
      ],
      'outbounds': [
        {
          'type': 'urltest',
          'tag': 'urltest',
          'outbounds': ['a', 'b'],
          'url': 'https://www.gstatic.com/generate_204?token=SECRETTOKEN',
          'interval': '3m',
        },
        {
          'type': 'vless',
          'tag': 'a',
          'server': 'example.com',
          'server_port': 443,
          'uuid': '11111111-2222-3333-4444-555555555555',
          'transport': {'type': 'ws', 'path': '/secret-path'},
          'tls': {'enabled': true, 'server_name': 'example.com'},
        },
        {
          'type': 'vless',
          'tag': 'b',
          'server': 'example.org',
          'server_port': 443,
          'uuid': 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
          'password': 'hunter2secret',
        },
        {'type': 'direct', 'tag': 'direct'},
      ],
      'route': {
        'final': 'urltest',
        'default_domain_resolver': 'dns-resolver',
        'auto_detect_interface': true,
        'rules': [
          {'action': 'sniff'},
          {'protocol': 'dns', 'action': 'hijack-dns'},
          {'ip_is_private': true, 'outbound': 'direct'},
        ],
        'rule_set': [
          {'type': 'local', 'tag': 'geosite-cn'},
        ],
      },
      'experimental': {
        'clash_api': {
          'external_controller': '127.0.0.1:3057',
          'secret': 'clashsecretvalue',
        },
      },
    };
    final out = DiagnosticsExport.summarizeConfig(config);
    expect(out, contains('transports: tcp(none)=2 ws=1'));
    expect(out, contains('route.final=urltest'));
    expect(out, contains('dns.final=dns-proxy'));
    expect(out, contains('secret_present=true'));
    expect(out, isNot(contains('11111111-2222')));
    expect(out, isNot(contains('hunter2secret')));
    expect(out, isNot(contains('clashsecretvalue')));
    expect(out, isNot(contains('SECRETTOKEN')));
    expect(out, isNot(contains('/secret-path')));
  });

  test('redact masks uuid, kv secrets and url queries', () {
    final line =
        'dial uuid=11111111-2222-3333-4444-555555555555 password=hunter2 '
        'GET https://example.com/sub?token=abc123 failed';
    final out = DiagnosticsExport.redact(line);
    expect(out, isNot(contains('11111111')));
    expect(out, isNot(contains('hunter2')));
    expect(out, isNot(contains('abc123')));
    expect(out, contains('example.com/sub'));
  });
}
