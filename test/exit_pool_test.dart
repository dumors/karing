import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/diagnostics_export.dart';
import 'package:karing/app/utils/exit_pool.dart';

const testCa = '''
-----BEGIN CERTIFICATE-----
MIIDFzCCAf+gAwIBAgIUW4XlbHVdvXU7bJXxk0E8HOybDpowDQYJKoZIhvcNAQEL
BQAwGzEZMBcGA1UEAwwQRWFzeUxpbmsgVGVzdCBDQTAeFw0yNzAxMDIwNzU1NDla
Fw0zNjEyMzAwNzU1NDlaMBsxGTAXBgNVBAMMEEVhc3lMaW5rIFRlc3QgQ0EwggEi
MA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQC4jl3goxpFD5Kv6o4NSFvKkiGf
BhtlUFl02nqybXF/2Tec4hP+Ps9W8VpqEK0QSUr0lEG1XutTCWOKA3wYl+crJJcS
fx0gO9RZH3YFw2p+EfeBfIQwrwTSNbfCmbCa7z0NCuiWSi4HMgd8LAyqQ0CF6S3p
si0RIq9Ty3IVyCq9IdE/0kC4eE86l+yNKpJYV9a77oHMi0L/NJvI7VHKHGAr+8Mo
kRIaMbGQA1k1UtMHtq2Op5B7OoBGzYvWdsMhzSMp9u6mRHxWaFigtzOZR+YXKlQK
RYYj6LHNdW0UXAhKb/YXWykexSd4CI6jMQmDcmaKiv/+6PfCUfl85Oq4RYbXAgMB
AAGjUzBRMB0GA1UdDgQWBBQkL4kciy2YwlWBoPmV/AHTyu9zwjAfBgNVHSMEGDAW
gBQkL4kciy2YwlWBoPmV/AHTyu9zwjAPBgNVHRMBAf8EBTADAQH/MA0GCSqGSIb3
DQEBCwUAA4IBAQAaUG4iuVxdsVeLMv8kOXHC1e8hNptnaj+41hbJ072WwPFDj7cu
z91dKxHWGcgzls6n/McIsgmYOq0baIz5lJwq86VN41rxMkutMwIJHfA0kaVdysVp
zxNjjLFwQVBhTPUBZwTCVK1sAOUVwvD7CNsa4WQq6AfZl7G9/ebOI/lbqngSw5Hh
qitXFNfWfuN521hhnpsTQMqZjq/BACUGNmNA+5egN4mxW/YjKq7wTJ1GHX+dIqXu
wP1xGbUeBzmBa53M/cHbQLl32PnjPsTv8/9GRHgmF9fqNo6vb5KqPngFCiII0VC7
1YUPcRkbj9OyFekML6pkTwPxmxfwbqmHpWEM
-----END CERTIFICATE-----''';

String sampleOvpn({String proto = 'udp', String remote = '203.0.113.10'}) =>
    '''
client
dev tun
proto $proto
remote $remote 1194
auth-user-pass
data-ciphers AES-256-GCM:AES-128-GCM
auth SHA256
ping 10
ping-restart 60
<ca>
$testCa
</ca>
<tls-auth>
-----BEGIN OpenVPN Static key V1-----
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
0123456789abcdef0123456789abcdef
-----END OpenVPN Static key V1-----
</tls-auth>
key-direction 1
''';

void main() {
  group('wireguard shape conversion', () {
    test('clash shape -> endpoint, allowed-ips/keepalive preserved', () {
      final endpoint = normalizeWireguardEndpoint({
        'type': 'wireguard',
        'private-key': '0G0H5Avf1E76jKVMcIfFHMAjjPXF09R1wt0J60QkKX0=',
        'ip': '172.16.0.2',
        'ipv6': 'fd00::2',
        'mtu': 1280,
        'peers': [
          {
            'server': '162.159.192.1',
            'port': 2408,
            'public-key': 'hy+5yzVxTWsjnn6Pdb+Cl5Rm46cBLFPN+kkBckVhAGk=',
            'allowed-ips': ['0.0.0.0/0'],
            'persistent-keepalive': 25,
            'reserved': [1, 2, 3],
          },
        ],
      }, tag: 'wg-1')!;
      expect(endpoint['type'], 'wireguard');
      expect(endpoint['address'], ['172.16.0.2/32', 'fd00::2/128']);
      final peer = (endpoint['peers'] as List).first as Map;
      expect(peer['address'], '162.159.192.1');
      expect(peer['allowed_ips'], ['0.0.0.0/0']);
      expect(peer['persistent_keepalive_interval'], 25);
      expect(peer['reserved'], [1, 2, 3]);
    });

    test('flat sing-box shape and .conf parse', () {
      final flat = normalizeWireguardEndpoint({
        'private_key': '0G0H5Avf1E76jKVMcIfFHMAjjPXF09R1wt0J60QkKX0=',
        'local_address': ['10.2.0.2/32'],
        'server': '203.0.113.5',
        'server_port': 51820,
        'peer_public_key': 'hy+5yzVxTWsjnn6Pdb+Cl5Rm46cBLFPN+kkBckVhAGk=',
        'allowed_ips': ['0.0.0.0/0', '::/0'],
      }, tag: 'wg-2')!;
      expect((flat['peers'] as List).first['port'], 51820);

      final conf = parseWireguardConf('''
[Interface]
PrivateKey = 0G0H5Avf1E76jKVMcIfFHMAjjPXF09R1wt0J60QkKX0=
Address = 10.2.0.2/32, fd00::2/128
DNS = 10.2.0.1
[Peer]
PublicKey = hy+5yzVxTWsjnn6Pdb+Cl5Rm46cBLFPN+kkBckVhAGk=
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = nl.proton.example:51820
PersistentKeepalive = 25
''', tag: 'proton-wg')!;
      expect(conf['address'], ['10.2.0.2/32', 'fd00::2/128']);
      final peer = (conf['peers'] as List).first as Map;
      expect(peer['address'], 'nl.proton.example');
      expect(peer['persistent_keepalive_interval'], 25);
    });

    test('incomplete wireguard returns null', () {
      expect(
        normalizeWireguardEndpoint({'private_key': 'x'}, tag: 'bad'),
        isNull,
      );
    });
  });

  group('openvpn parsing', () {
    test('proton ovpn -> openvpn-client endpoint with credentials', () {
      final endpoint = parseOvpn(
        sampleOvpn(),
        tag: 'proton-1',
        username: 'user123',
        password: 'secretpass',
      )!;
      expect(endpoint['type'], 'openvpn-client');
      expect(endpoint['username'], 'user123');
      expect((endpoint['servers'] as List).first['network'], 'udp');
      expect(endpoint['data_ciphers'], ['AES-256-GCM', 'AES-128-GCM']);
      expect(endpoint['ping_interval'], '10s');
      final tls = endpoint['tls'] as Map;
      expect((tls['certificate'] as List).first, contains('BEGIN CERT'));
      expect((tls['control_wrap'] as Map)['type'], 'tls_auth');
      expect((tls['control_wrap'] as Map)['direction'], 'client');
    });

    test('tcpOnly rejects udp (home carrier dial)', () {
      expect(parseOvpn(sampleOvpn(), tag: 'h', tcpOnly: true), isNull);
      expect(
        parseOvpn(sampleOvpn(proto: 'tcp'), tag: 'h', tcpOnly: true),
        isNotNull,
      );
    });
  });

  group('vpngate filtering', () {
    String row({
      required String host,
      required String ip,
      required String country,
      required int score,
      String proto = 'tcp',
      String operator = 'home user',
    }) {
      final config = base64.encode(
        utf8.encode(sampleOvpn(proto: proto, remote: ip)),
      );
      return '$host,$ip,$score,50,1000000,$country,${country == 'JP' ? 'Japan' : 'Korea'},'
              '3,10,100,1,2,$operator,,$config'
          .replaceFirst(
            '$country,${country == 'JP' ? 'Japan' : 'Korea'}',
            '${country == 'JP' ? 'Japan' : 'Korea'},$country',
          );
    }

    test('picks volunteers, drops public-vpn/datacenter/udp', () {
      final csv = [
        '*vpn_servers',
        '#HostName,IP,Score,Ping,Speed,CountryLong,CountryShort,NumVpnSessions,Uptime,TotalUsers,TotalTraffic,LogType,Operator,Message,OpenVPN_ConfigData_Base64',
        row(host: 'vpn1', ip: '203.0.113.1', country: 'JP', score: 900),
        row(host: 'vpn2', ip: '198.51.100.2', country: 'KR', score: 800),
        row(host: 'public-vpn-1', ip: '203.0.113.3', country: 'JP', score: 999),
        row(
          host: 'vpn4',
          ip: '203.0.113.4',
          country: 'JP',
          score: 950,
          operator: 'datacenter hosting',
        ),
        row(
          host: 'vpn5',
          ip: '203.0.113.5',
          country: 'JP',
          score: 940,
          proto: 'udp',
        ),
      ].join('\n');
      final slots = homeExitSlotsFromCsv(csv, count: 8);
      expect(slots.length, 2);
      expect(slots.map((s) => s.country), containsAll(['JP', 'KR']));
      expect(slots.first.endpoint['detour'], 'urltest');
      expect(slots.first.label, startsWith('家宽'));
    });
  });

  group('warp', () {
    test('x25519 RFC7748 vector', () {
      List<int> hex(String s) => [
        for (var i = 0; i < s.length; i += 2)
          int.parse(s.substring(i, i + 2), radix: 16),
      ];
      // RFC 7748 Alice keypair.
      final public = x25519PublicKey(
        hex('77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a'),
      );
      expect(
        public.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        '8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a',
      );
    });

    test('free registration parses device, 36 endpoints labeled', () async {
      Future<({int status, String body})> http(
        String method,
        String url,
        Map<String, String> headers,
        String? body,
      ) async {
        return (
          status: 200,
          body: jsonEncode({
            'id': 'dev1',
            'token': 'tok',
            'warp_enabled': true,
            'config': {
              'client_id': base64.encode([9, 8, 7]),
              'interface': {
                'addresses': {'v4': '172.16.0.2', 'v6': 'fd00::2'},
              },
              'peers': [
                {'public_key': 'hy+5yzVxTWsjnn6Pdb+Cl5Rm46cBLFPN+kkBckVhAGk='},
              ],
            },
          }),
        );
      }

      final device = await registerFreeWarpDevice(
        http,
        privateKeyBytes: List.filled(32, 7),
      );
      expect(device.ipv4, '172.16.0.2');
      expect(device.reserved, [9, 8, 7]);
      final free = warpExitEndpoints(device, team: false);
      final team = warpExitEndpoints(device, team: true);
      expect(free.length, 36);
      expect(free.first.label, startsWith('免费WARP'));
      expect(team.first.label, startsWith('团队WARP'));
      expect(free.first.endpoint['type'], 'wireguard');
    });

    test('team enrollment parse + expired token error', () async {
      final enrollment = parseWarpTeamEnrollment(
        'com.cloudflare.warp://myteam.cloudflareaccess.com/auth?token=eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.signature',
      )!;
      expect(enrollment.team, 'myteam');
      expect(
        () => registerTeamWarpDevice(
          (m, u, h, b) async => (status: 403, body: ''),
          jwt: enrollment.token,
        ),
        throwsA(isA<WarpRegistrationException>()),
      );
    });
  });

  group('proton import', () {
    test('ovpn and conf import, region guess, bad content throws', () {
      final ovpn = importProtonConfig(
        sampleOvpn(),
        tag: 'proton-1',
        fileName: 'proton-nl-01.ovpn',
        username: 'u',
        password: 'p',
      );
      expect(ovpn.region, 'NL');
      expect(ovpn.label, 'Proton-NL');
      expect(
        () => importProtonConfig('hello', tag: 'x'),
        throwsFormatException,
      );
    });

    test('diagnostics redaction hides credentials', () {
      final redacted = DiagnosticsExport.redact(
        'username=user123 password=secretpass private_key=abc123',
      );
      expect(redacted, isNot(contains('secretpass')));
      expect(redacted, isNot(contains('abc123')));
      final summary = DiagnosticsExport.summarizeConfig({
        'outbounds': [],
        'endpoints': [
          {
            'type': 'openvpn-client',
            'tag': 'proton-1',
            'username': 'user123',
            'password': 'secretpass',
          },
        ],
      });
      expect(summary, contains('proton-1'));
      expect(summary, isNot(contains('secretpass')));
      expect(summary, isNot(contains('user123')));
    });
  });
}
