// Exit pool: WARP (free + Zero Trust team), VPNGate home exits and
// user-imported Proton configs, all as official sing-box endpoints,
// plus the MASQUE exit (usque child process exposing a local SOCKS5,
// see UsqueManager; official sing-box 1.14 has no MASQUE itself).
//
// * WARP WireGuard may fail on some networks; the engine then falls
//   back instead of squatting. MASQUE is a plain socks outbound to
//   127.0.0.1:<usque port> and races as an ordinary exit candidate:
//   unmeasured/slow MASQUE is demoted, never squats (see planner).
// * Home exits are VPNGate OpenVPN volunteers (TCP, dialed through
//   the urltest carrier so sites see the volunteer), 6-8 slots,
//   dead slots are replaced on refresh.
// * Proton has no login-free path: the user exports .ovpn/.conf from
//   Proton and imports it here. Credentials stay in local settings
//   only and are redacted from diagnostics.
// Parsing/generation here is pure (HTTP injected) so it is unit
// tested with synthetic samples.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:karing/app/utils/service_groups.dart';

// ---------------------------------------------------------------------------
// WireGuard endpoint normalization
// ---------------------------------------------------------------------------

List<String> _stringList(Object? value) {
  if (value is List) {
    return value.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
  }
  if (value is String && value.isNotEmpty) {
    return value
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }
  return [];
}

String _str(Map map, List<String> keys) {
  for (final key in keys) {
    final v = map[key];
    if (v != null && v.toString().isNotEmpty) return v.toString();
  }
  return '';
}

int _int(Object? value) =>
    value is num ? value.toInt() : int.tryParse(value?.toString() ?? '') ?? 0;

/// Normalize any known WireGuard node shape into the official
/// sing-box endpoint shape ({address, private_key, peers:[...]}),
/// preserving AllowedIPs / persistent keepalive / reserved.
/// Shapes handled: already-official, Clash (private-key, ip/ipv6,
/// peers[{server,port,public-key,allowed-ips,...}]), flat sing-box
/// outbound (private_key, local_address, server/server_port,
/// peer_public_key). Returns null when key/address/peer missing.
Map<String, dynamic>? normalizeWireguardEndpoint(
  Map<String, dynamic> raw, {
  required String tag,
  String detour = '',
}) {
  final privateKey = _str(raw, ['private_key', 'private-key', 'privateKey']);
  if (privateKey.isEmpty) return null;
  var address = _stringList(raw['address'] ?? raw['local_address']);
  if (address.isEmpty) {
    final ip = _str(raw, ['ip']);
    final ipv6 = _str(raw, ['ipv6']);
    address = [
      if (ip.isNotEmpty) ip.contains('/') ? ip : '$ip/32',
      if (ipv6.isNotEmpty) ipv6.contains('/') ? ipv6 : '$ipv6/128',
    ];
  } else {
    address = [
      for (final a in address)
        a.contains('/') ? a : (a.contains(':') ? '$a/128' : '$a/32'),
    ];
  }
  if (address.isEmpty) return null;

  final peers = <Map<String, dynamic>>[];
  final rawPeers = raw['peers'];
  if (rawPeers is List && rawPeers.isNotEmpty) {
    for (final entry in rawPeers) {
      if (entry is! Map) continue;
      final peerAddress = _str(entry, ['address', 'server', 'endpoint']);
      final publicKey = _str(entry, ['public_key', 'public-key', 'publicKey']);
      if (publicKey.isEmpty) continue;
      var allowed = _stringList(entry['allowed_ips'] ?? entry['allowed-ips']);
      if (allowed.isEmpty) allowed = ['0.0.0.0/0', '::/0'];
      final keepalive = _int(
        entry['persistent_keepalive_interval'] ??
            entry['persistent-keepalive'] ??
            entry['persistent_keepalive'],
      );
      final reservedRaw = entry['reserved'];
      final peer = <String, dynamic>{
        if (peerAddress.isNotEmpty) 'address': peerAddress,
        'port': _int(entry['port'] ?? raw['server_port']),
        'public_key': publicKey,
        'allowed_ips': allowed,
        if (keepalive > 0) 'persistent_keepalive_interval': keepalive,
        if (reservedRaw is List && reservedRaw.isNotEmpty)
          'reserved': reservedRaw.map(_int).toList(),
      };
      final psk = _str(entry, ['pre_shared_key', 'pre-shared-key']);
      if (psk.isNotEmpty) peer['pre_shared_key'] = psk;
      peers.add(peer);
    }
  } else {
    final publicKey = _str(raw, [
      'peer_public_key',
      'public_key',
      'public-key',
    ]);
    final server = _str(raw, ['server', 'endpoint']);
    if (publicKey.isEmpty || server.isEmpty) return null;
    var allowed = _stringList(raw['allowed_ips'] ?? raw['allowed-ips']);
    if (allowed.isEmpty) allowed = ['0.0.0.0/0', '::/0'];
    final keepalive = _int(
      raw['persistent_keepalive_interval'] ??
          raw['persistent-keepalive'] ??
          raw['persistent_keepalive'],
    );
    peers.add({
      'address': server,
      'port': _int(raw['server_port'] ?? raw['port']),
      'public_key': publicKey,
      'allowed_ips': allowed,
      if (keepalive > 0) 'persistent_keepalive_interval': keepalive,
      if (raw['reserved'] is List)
        'reserved': (raw['reserved'] as List).map(_int).toList(),
      if (_str(raw, ['pre_shared_key', 'pre-shared-key']).isNotEmpty)
        'pre_shared_key': _str(raw, ['pre_shared_key', 'pre-shared-key']),
    });
  }
  if (peers.isEmpty) return null;
  final mtu = _int(raw['mtu']);
  final effectiveDetour = detour.isNotEmpty ? detour : _str(raw, ['detour']);
  return {
    'type': 'wireguard',
    'tag': tag,
    'address': address,
    'private_key': privateKey,
    if (mtu > 0) 'mtu': mtu,
    'peers': peers,
    if (effectiveDetour.isNotEmpty && effectiveDetour != 'direct')
      'detour': effectiveDetour,
  };
}

/// Parse a WireGuard .conf (Proton export shape) into an endpoint.
Map<String, dynamic>? parseWireguardConf(
  String content, {
  required String tag,
  String detour = '',
}) {
  final sections = <String, Map<String, String>>{};
  var current = '';
  for (final rawLine in content.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) {
      continue;
    }
    if (line.startsWith('[') && line.endsWith(']')) {
      current = line.substring(1, line.length - 1).trim().toLowerCase();
      sections.putIfAbsent(current, () => {});
      continue;
    }
    final eq = line.indexOf('=');
    if (eq <= 0 || current.isEmpty) continue;
    sections[current]![line.substring(0, eq).trim().toLowerCase()] = line
        .substring(eq + 1)
        .trim();
  }
  final iface = sections['interface'];
  final peer = sections['peer'];
  if (iface == null || peer == null) return null;
  final endpoint = peer['endpoint'] ?? '';
  final colon = endpoint.lastIndexOf(':');
  if (colon <= 0) return null;
  final server = endpoint
      .substring(0, colon)
      .replaceAll(RegExp(r'^\[|\]$'), '');
  final port = int.tryParse(endpoint.substring(colon + 1)) ?? 0;
  return normalizeWireguardEndpoint(
    {
      'private_key': iface['privatekey'] ?? '',
      'address': _stringList(iface['address']),
      'mtu': int.tryParse(iface['mtu'] ?? '') ?? 0,
      'peers': [
        {
          'address': server,
          'port': port,
          'public_key': peer['publickey'] ?? '',
          'pre_shared_key': peer['presharedkey'] ?? '',
          'allowed_ips': _stringList(peer['allowedips']),
          'persistent_keepalive_interval':
              int.tryParse(peer['persistentkeepalive'] ?? '') ?? 0,
        },
      ],
    },
    tag: tag,
    detour: detour,
  );
}

// ---------------------------------------------------------------------------
// OpenVPN .ovpn parsing (home exits + Proton share this)
// ---------------------------------------------------------------------------

List<String> _pemLines(String pem) =>
    pem.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();

/// Parse an .ovpn client config into an official openvpn-client
/// endpoint. [username]/[password] fill auth-user-pass when the file
/// does not carry them inline. Returns null when remote/CA missing.
Map<String, dynamic>? parseOvpn(
  String content, {
  required String tag,
  String username = '',
  String password = '',
  String detour = '',
  bool tcpOnly = false,
}) {
  final blocks = <String, String>{};
  final directives = <String, List<List<String>>>{};
  String? block;
  final blockText = StringBuffer();
  for (final rawLine in content.split('\n')) {
    final line = rawLine.trim();
    if (block != null) {
      if (line == '</$block>') {
        blocks[block] = blockText.toString().trim();
        block = null;
        blockText.clear();
      } else {
        blockText.writeln(rawLine);
      }
      continue;
    }
    if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) {
      continue;
    }
    final open = RegExp(r'^<([\w-]+)>$').firstMatch(line);
    if (open != null) {
      block = open.group(1);
      continue;
    }
    final parts = line.split(RegExp(r'\s+'));
    directives
        .putIfAbsent(parts.first.toLowerCase(), () => [])
        .add(parts.sublist(1));
  }
  String? value(String key) => directives[key]?.first.firstOrNull;
  final proto = (value('proto') ?? 'udp').toLowerCase();
  final network = proto.startsWith('tcp') ? 'tcp' : 'udp';
  if (tcpOnly && network != 'tcp') return null;
  final remotes = directives['remote'] ?? const [];
  if (remotes.isEmpty) return null;
  final ca = blocks['ca'];
  if (ca == null || ca.isEmpty) return null;

  var user = username;
  var pass = password;
  final inlineAuth = blocks['auth-user-pass'];
  if (inlineAuth != null) {
    final lines = _pemLines(inlineAuth);
    if (lines.isNotEmpty && user.isEmpty) user = lines.first;
    if (lines.length > 1 && pass.isEmpty) pass = lines[1];
  }

  final servers = <Map<String, dynamic>>[];
  for (final remote in remotes) {
    if (remote.length < 2) continue;
    final port = int.tryParse(remote[1]);
    if (port == null || port <= 0) continue;
    final remoteProto = remote.length > 2
        ? (remote[2].toLowerCase().startsWith('tcp') ? 'tcp' : 'udp')
        : network;
    if (tcpOnly && remoteProto != 'tcp') continue;
    servers.add({
      'server': remote[0],
      'server_port': port,
      'network': remoteProto,
    });
  }
  if (servers.isEmpty) return null;

  final tls = <String, dynamic>{
    'certificate': _pemLines(ca),
    if (blocks['cert'] != null && blocks['key'] != null) ...{
      'client_certificate': _pemLines(blocks['cert']!),
      'client_key': _pemLines(blocks['key']!),
    },
  };
  final verifyName = directives['verify-x509-name']?.first;
  if (verifyName != null && verifyName.isNotEmpty) {
    tls['server_name'] = verifyName.first;
  }
  // Control-channel wrapping: tls-crypt-v2 > tls-auth > tls-crypt.
  final keyDirection = value('key-direction');
  if (blocks['tls-crypt-v2'] != null) {
    tls['control_wrap'] = {
      'type': 'tls_crypt_v2',
      'key': _pemLines(blocks['tls-crypt-v2']!),
    };
  } else if (blocks['tls-auth'] != null) {
    tls['control_wrap'] = {
      'type': 'tls_auth',
      'key': _pemLines(blocks['tls-auth']!),
      if (keyDirection == '0')
        'direction': 'server'
      else if (keyDirection == '1')
        'direction': 'client',
    };
  } else if (blocks['tls-crypt'] != null) {
    tls['control_wrap'] = {
      'type': 'tls_crypt',
      'key': _pemLines(blocks['tls-crypt']!),
    };
  }

  final dataCiphers = value('data-ciphers')?.split(':');
  final cipher = value('cipher');
  final ping = int.tryParse(value('ping') ?? '');
  final pingRestart = int.tryParse(value('ping-restart') ?? '');
  final mtu = int.tryParse(value('tun-mtu') ?? value('mtu') ?? '');
  return {
    'type': 'openvpn-client',
    'tag': tag,
    'servers': servers,
    'network': network,
    if (user.isNotEmpty) 'username': user,
    if (pass.isNotEmpty) 'password': pass,
    'tls': tls,
    if (dataCiphers != null && dataCiphers.isNotEmpty)
      'data_ciphers': dataCiphers
    else if (cipher != null)
      'data_ciphers': [cipher],
    if (value('auth') != null) 'auth': value('auth'),
    if (value('comp-lzo') != null) 'compression_lzo': value('comp-lzo'),
    if (value('compress') != null) 'compression': value('compress'),
    if (ping != null && ping > 0) 'ping_interval': '${ping}s',
    if (pingRestart != null && pingRestart > 0)
      'ping_restart': '${pingRestart}s',
    'mtu': mtu ?? 1400,
    if (detour.isNotEmpty && detour != 'direct') 'detour': detour,
  };
}

// ---------------------------------------------------------------------------
// VPNGate home exits (filtering ported from FlClash home_exit)
// ---------------------------------------------------------------------------

const homeExitSources = [
  'https://www.vpngate.net/api/iphone/',
  'https://zjh012600.github.io/laobing-homeip/vpngate.csv',
  'https://cdn.jsdelivr.net/gh/zjh012600/laobing-homeip@main/mirror/vpngate.csv',
  'https://raw.githubusercontent.com/zjh012600/laobing-homeip/main/mirror/vpngate.csv',
];

const _homeCountryRank = [
  'JP',
  'KR',
  'TW',
  'SG',
  'US',
  'AU',
  'CA',
  'GB',
  'DE',
  'NL',
  'FR',
];
const _nearCountries = {'JP', 'KR', 'TW', 'SG'};
final _notHome = RegExp(
  r'academic|university|datacenter|data center|hosting|cloud',
  caseSensitive: false,
);

class HomeExitSlot {
  final String tag;
  final String country;
  final String server;
  final Map<String, dynamic> endpoint;
  int failures;
  int? latencyMs;

  HomeExitSlot({
    required this.tag,
    required this.country,
    required this.server,
    required this.endpoint,
    this.failures = 0,
    this.latencyMs,
  });

  String get label => '家宽$country-${tag.split('-').last}';

  Map<String, dynamic> toJson() => {
    'tag': tag,
    'country': country,
    'server': server,
    'endpoint': endpoint,
    'failures': failures,
    'latency_ms': latencyMs,
  };

  static HomeExitSlot? fromJson(Object? json) {
    if (json is! Map || json['endpoint'] is! Map) return null;
    return HomeExitSlot(
      tag: json['tag']?.toString() ?? '',
      country: json['country']?.toString() ?? '',
      server: json['server']?.toString() ?? '',
      endpoint: Map<String, dynamic>.from(json['endpoint'] as Map),
      failures: _int(json['failures']),
      latencyMs: json['latency_ms'] is num
          ? (json['latency_ms'] as num).toInt()
          : null,
    );
  }
}

class _Volunteer {
  final String ip;
  final String country;
  final int score;
  final int ping;
  final int speed;
  final int sessions;
  final Map<String, dynamic> endpoint;
  const _Volunteer(
    this.ip,
    this.country,
    this.score,
    this.ping,
    this.speed,
    this.sessions,
    this.endpoint,
  );
  String get subnet => ip.split('.').take(3).join('.');
  int get tier => ping <= 120 && sessions <= 12 ? 0 : 1;
  int get port =>
      ((endpoint['servers'] as List).first as Map)['server_port'] as int;
}

/// VPNGate CSV -> home slots (best first, countries round-robin,
/// TCP only because the carrier dial is a proxy TCP dial, one /24
/// each, datacenter/public-vpn hosts excluded).
List<HomeExitSlot> homeExitSlotsFromCsv(
  String csv, {
  int count = 8,
  String detour = 'urltest',
  Set<String> excludeServers = const {},
}) {
  final volunteers = <_Volunteer>[];
  for (final line in csv.split('\n')) {
    final v = _volunteerOf(line.trim(), detour);
    if (v != null && !excludeServers.contains(v.ip)) volunteers.add(v);
  }
  int portRank(int port) => port == 443 ? 0 : (port == 992 ? 1 : 2);
  volunteers.sort((a, b) {
    var c = a.tier.compareTo(b.tier);
    if (c != 0) return c;
    c = b.score.compareTo(a.score);
    if (c != 0) return c;
    c = portRank(a.port).compareTo(portRank(b.port));
    if (c != 0) return c;
    c = a.sessions.compareTo(b.sessions);
    if (c != 0) return c;
    c = b.speed.compareTo(a.speed);
    return c != 0 ? c : a.ping.compareTo(b.ping);
  });
  final byCountry = <String, List<_Volunteer>>{
    for (final country in _homeCountryRank)
      country: [
        for (final v in volunteers)
          if (v.country == country) v,
      ],
  };
  final picked = <_Volunteer>[];
  final subnets = <String>{};
  final weighted = [
    for (final country in _homeCountryRank) ...[
      country,
      if (_nearCountries.contains(country)) country,
    ],
  ];
  final taken = <String, int>{};
  var progressed = true;
  while (picked.length < count && progressed) {
    progressed = false;
    for (final country in weighted) {
      final candidates = byCountry[country]!;
      var index = taken[country] ?? 0;
      while (index < candidates.length &&
          subnets.contains(candidates[index].subnet)) {
        index++;
      }
      taken[country] = index;
      if (index >= candidates.length) continue;
      final volunteer = candidates[index];
      taken[country] = index + 1;
      subnets.add(volunteer.subnet);
      picked.add(volunteer);
      progressed = true;
      if (picked.length >= count) break;
    }
  }
  return [
    for (final (index, v) in picked.indexed)
      HomeExitSlot(
        tag: 'home-${index + 1}',
        country: v.country,
        server: v.ip,
        endpoint: {...v.endpoint, 'tag': 'home-${index + 1}'},
      ),
  ];
}

_Volunteer? _volunteerOf(String line, String detour) {
  if (line.isEmpty || line.startsWith('*') || line.startsWith('#')) {
    return null;
  }
  final fields = line.split(',');
  if (fields.length < 15) return null;
  if (fields[0].trim().toLowerCase().startsWith('public-vpn')) return null;
  final country = fields[6].trim().toUpperCase();
  if (!_homeCountryRank.contains(country)) return null;
  final operator = fields.sublist(12, fields.length - 1).join(',');
  if (_notHome.hasMatch(operator)) return null;
  final sessions = int.tryParse(fields[7].trim()) ?? 0;
  if (sessions > 30) return null;
  final ping = int.tryParse(fields[3].trim());
  if (ping != null && ping > 300) return null;
  final String config;
  try {
    config = utf8.decode(base64.decode(fields.last.trim()));
  } on FormatException {
    return null;
  }
  final endpoint = parseOvpn(
    config,
    tag: 'home-tmp',
    username: 'vpn',
    password: 'vpn',
    detour: detour,
    tcpOnly: true,
  );
  if (endpoint == null) return null;
  return _Volunteer(
    fields[1].trim(),
    country,
    int.tryParse(fields[2].trim()) ?? 0,
    ping ?? 1 << 30,
    int.tryParse(fields[4].trim()) ?? 0,
    sessions,
    endpoint,
  );
}

// ---------------------------------------------------------------------------
// WARP registration (free + team), WireGuard endpoints
// ---------------------------------------------------------------------------

const warpEndpoints = <(String, int)>[
  ('162.159.192.1', 2408),
  ('162.159.193.1', 2408),
  ('162.159.192.2', 2408),
  ('162.159.193.2', 2408),
  ('162.159.192.3', 2408),
  ('162.159.193.3', 2408),
  ('162.159.193.1', 500),
  ('162.159.195.1', 1701),
  ('188.114.96.1', 4500),
  ('188.114.97.1', 4443),
  ('188.114.98.1', 8443),
  ('188.114.99.1', 8095),
  ('162.159.192.2', 500),
  ('162.159.193.2', 1701),
  ('162.159.195.2', 4500),
  ('188.114.96.2', 4443),
  ('188.114.97.2', 8443),
  ('188.114.98.2', 8095),
  ('188.114.99.2', 2408),
  ('162.159.192.3', 1701),
  ('162.159.193.3', 4500),
  ('162.159.195.3', 4443),
  ('188.114.96.3', 8443),
  ('188.114.97.3', 8095),
  ('188.114.98.3', 2408),
  ('188.114.99.3', 500),
  ('162.159.192.5', 4500),
  ('162.159.193.5', 4443),
  ('162.159.195.5', 8443),
  ('188.114.96.5', 8095),
  ('188.114.97.5', 2408),
  ('188.114.98.5', 500),
  ('188.114.99.5', 1701),
  ('162.159.192.8', 4443),
  ('162.159.193.8', 8443),
  ('188.114.96.8', 2408),
];

class WarpDevice {
  final String privateKey;
  final List<int> reserved;
  final String ipv4;
  final String ipv6;
  final String serverPublicKey;
  final String deviceId;
  final String token;
  final DateTime registeredAt;

  const WarpDevice({
    required this.privateKey,
    required this.reserved,
    required this.ipv4,
    required this.ipv6,
    required this.serverPublicKey,
    required this.deviceId,
    required this.token,
    required this.registeredAt,
  });

  Map<String, dynamic> toJson() => {
    'private_key': privateKey,
    'reserved': reserved,
    'ipv4': ipv4,
    'ipv6': ipv6,
    'server_public_key': serverPublicKey,
    'device_id': deviceId,
    'token': token,
    'registered_at': registeredAt.toIso8601String(),
  };

  static WarpDevice? fromJson(Object? json) {
    if (json is! Map) return null;
    final privateKey = json['private_key']?.toString() ?? '';
    final ipv4 = json['ipv4']?.toString() ?? '';
    final at = DateTime.tryParse(json['registered_at']?.toString() ?? '');
    if (privateKey.isEmpty || ipv4.isEmpty || at == null) return null;
    return WarpDevice(
      privateKey: privateKey,
      reserved: json['reserved'] is List
          ? (json['reserved'] as List).map(_int).toList()
          : const [0, 0, 0],
      ipv4: ipv4,
      ipv6: json['ipv6']?.toString() ?? '',
      serverPublicKey: json['server_public_key']?.toString() ?? '',
      deviceId: json['device_id']?.toString() ?? '',
      token: json['token']?.toString() ?? '',
      registeredAt: at,
    );
  }
}

typedef WarpHttp =
    Future<({int status, String body})> Function(
      String method,
      String url,
      Map<String, String> headers,
      String? body,
    );

class WarpRegistrationException implements Exception {
  final String message;
  const WarpRegistrationException(this.message);
  @override
  String toString() => message;
}

const _fallbackServerPublicKey = 'bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=';
const _registrationVersions = [
  'v0a4471',
  'v0a2158',
  'v0a1922',
  'v0i1909051800',
];

WarpDevice? _deviceFromRegistration(
  ({int status, String body}) response, {
  required String privateKey,
  required DateTime registeredAt,
  WarpDevice? fallback,
}) {
  if (response.status < 200 || response.status >= 300) return null;
  Object? decoded;
  try {
    decoded = json.decode(response.body);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final root = decoded['result'] is Map ? decoded['result'] as Map : decoded;
  final config = root['config'];
  if (config is! Map) return fallback;
  final addresses = (config['interface'] as Map?)?['addresses'];
  final ipv4 = addresses is Map ? addresses['v4'] : null;
  if (ipv4 is! String || ipv4.isEmpty) return fallback;
  final peers = config['peers'];
  final peerKey = peers is List && peers.isNotEmpty && peers.first is Map
      ? (peers.first as Map)['public_key']
      : null;
  var reserved = fallback?.reserved ?? const <int>[];
  final clientId = config['client_id'];
  if (clientId is String && clientId.isNotEmpty) {
    try {
      final bytes = base64.decode(clientId);
      if (bytes.length >= 3) reserved = bytes.sublist(0, 3);
    } on FormatException {
      // keep zero reserved
    }
  }
  if (reserved.length != 3) reserved = const [0, 0, 0];
  return WarpDevice(
    privateKey: privateKey,
    reserved: reserved,
    ipv4: ipv4,
    ipv6: addresses is Map && addresses['v6'] is String
        ? addresses['v6'] as String
        : fallback?.ipv6 ?? '',
    serverPublicKey: peerKey is String && peerKey.isNotEmpty
        ? peerKey
        : fallback?.serverPublicKey ?? _fallbackServerPublicKey,
    deviceId: root['id']?.toString() ?? fallback?.deviceId ?? '',
    token: root['token']?.toString() ?? fallback?.token ?? '',
    registeredAt: registeredAt,
  );
}

/// Free WARP device registration via Cloudflare's client API.
Future<WarpDevice> registerFreeWarpDevice(
  WarpHttp http, {
  List<int>? privateKeyBytes,
  DateTime? now,
}) async {
  final random = Random.secure();
  final privateKey =
      privateKeyBytes ?? List<int>.generate(32, (_) => random.nextInt(256));
  final registeredAt = now ?? DateTime.now();
  final serial = [
    for (var i = 0; i < 16; i++) random.nextInt(16).toRadixString(16),
  ].join();
  Object? lastError;
  for (final version in _registrationVersions) {
    final base = 'https://api.cloudflareclient.com/$version';
    try {
      var response = await http(
        'POST',
        '$base/reg',
        const {
          'CF-Client-Version': 'a-6.35-4471',
          'User-Agent': 'WARP for Android',
          'Content-Type': 'application/json',
        },
        json.encode({
          'key': base64.encode(x25519PublicKey(privateKey)),
          'install_id': '',
          'fcm_token': '',
          'tos': registeredAt.toUtc().toIso8601String(),
          'model': 'PC',
          'serial_number': serial,
          'key_type': 'curve25519',
          'tunnel_type': 'wireguard',
          'locale': 'en_US',
          'warp_enabled': true,
        }),
      );
      if (response.status == 429 ||
          response.body.contains('error code: 1015')) {
        lastError = WarpRegistrationException('rate limited on $version');
        continue;
      }
      var device = _deviceFromRegistration(
        response,
        privateKey: base64.encode(privateKey),
        registeredAt: registeredAt,
      );
      if (device == null) {
        lastError = WarpRegistrationException(
          'registration $version answered ${response.status}',
        );
        continue;
      }
      final decoded = json.decode(response.body);
      final warpEnabled = decoded is Map && decoded['warp_enabled'] == true;
      if (!warpEnabled && device.deviceId.isNotEmpty) {
        response = await http('PATCH', '$base/reg/${device.deviceId}', {
          'CF-Client-Version': 'a-6.35-4471',
          'User-Agent': 'WARP for Android',
          'Content-Type': 'application/json',
          'Authorization': 'Bearer ${device.token}',
        }, json.encode({'warp_enabled': true}));
        device =
            _deviceFromRegistration(
              response,
              privateKey: base64.encode(privateKey),
              registeredAt: registeredAt,
              fallback: device,
            ) ??
            device;
      }
      return device;
    } catch (e) {
      lastError = e;
    }
  }
  throw WarpRegistrationException('WARP 免费注册失败: $lastError');
}

/// Extract team + enrollment JWT from the Zero Trust /warp success
/// redirect (com.cloudflare.warp://<team>.cloudflareaccess.com/...).
({String? team, String token})? parseWarpTeamEnrollment(String input) {
  final jwt = RegExp(
    r'eyJ[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+',
  ).firstMatch(input);
  if (jwt == null) return null;
  final team = RegExp(
    r'com\.cloudflare\.warp://([a-zA-Z0-9-]+)\.cloudflareaccess\.com/',
  ).firstMatch(input);
  return (team: team?.group(1), token: jwt.group(0)!);
}

/// Register a WireGuard device into a Zero Trust team with the
/// enrollment JWT (expires in about a minute: use immediately).
Future<WarpDevice> registerTeamWarpDevice(
  WarpHttp http, {
  required String jwt,
  List<int>? privateKeyBytes,
  DateTime? now,
}) async {
  final random = Random.secure();
  final privateKey =
      privateKeyBytes ?? List<int>.generate(32, (_) => random.nextInt(256));
  final registeredAt = now ?? DateTime.now();
  final response = await http(
    'POST',
    'https://api.devices.cloudflare.com/v0/reg',
    {
      'CF-Client-Version': 'linux-2026.7.1377.0',
      'User-Agent': 'WARP for Linux',
      'Content-Type': 'application/json',
      'Cf-Access-Jwt-Assertion': jwt,
    },
    json.encode({
      'type': 'linux',
      'key': base64.encode(x25519PublicKey(privateKey)),
      'key_type': 'curve25519',
      'tunnel_type': 'wireguard',
      'tos': registeredAt.toUtc().toIso8601String(),
      'multi_user_enabled': true,
      'physical_device_id': null,
      'hardware_id': null,
    }),
  );
  if (response.status == 401 || response.status == 403) {
    throw const WarpRegistrationException('团队登录令牌已过期（约 60 秒失效），请重新点团队登录');
  }
  final device = _deviceFromRegistration(
    response,
    privateKey: base64.encode(privateKey),
    registeredAt: registeredAt,
  );
  if (device == null) {
    throw WarpRegistrationException('团队 WARP 注册失败: HTTP ${response.status}');
  }
  return device;
}

/// 36 WireGuard endpoints for a device, labels distinguish team/free.
/// No Amnezia junk: official sing-box has no such fields.
List<({String tag, String label, Map<String, dynamic> endpoint})>
warpExitEndpoints(WarpDevice device, {required bool team}) {
  final prefix = team ? 'warp-team' : 'warp-free';
  final labelPrefix = team ? '团队WARP' : '免费WARP';
  return [
    for (final (index, endpoint) in warpEndpoints.indexed)
      (
        tag: '$prefix-${index + 1}',
        label: '$labelPrefix ${index + 1}',
        endpoint: normalizeWireguardEndpoint({
          'private_key': device.privateKey,
          'address': [
            device.ipv4.contains('/') ? device.ipv4 : '${device.ipv4}/32',
            if (device.ipv6.isNotEmpty)
              device.ipv6.contains('/') ? device.ipv6 : '${device.ipv6}/128',
          ],
          'mtu': 1280,
          'peers': [
            {
              'address': endpoint.$1,
              'port': endpoint.$2,
              'public_key': device.serverPublicKey.isEmpty
                  ? _fallbackServerPublicKey
                  : device.serverPublicKey,
              'allowed_ips': ['0.0.0.0/0', '::/0'],
              'persistent_keepalive_interval': 25,
              'reserved': device.reserved,
            },
          ],
        }, tag: '$prefix-${index + 1}')!,
      ),
  ];
}

/// RFC 7748 X25519.
List<int> x25519PublicKey(List<int> privateKey) =>
    x25519(privateKey, Uint8List(32)..[0] = 9);

List<int> x25519(List<int> scalar, List<int> uCoordinate) {
  final p = (BigInt.one << 255) - BigInt.from(19);
  final k = Uint8List.fromList(scalar);
  k[0] &= 248;
  k[31] &= 127;
  k[31] |= 64;
  final x1 =
      _decodeLittleEndian(uCoordinate) & ((BigInt.one << 255) - BigInt.one);
  var x2 = BigInt.one;
  var z2 = BigInt.zero;
  var x3 = x1;
  var z3 = BigInt.one;
  var swap = 0;
  final a24 = BigInt.from(121665);
  for (var t = 254; t >= 0; t--) {
    final bit = (k[t >> 3] >> (t & 7)) & 1;
    swap ^= bit;
    if (swap == 1) {
      (x2, x3) = (x3, x2);
      (z2, z3) = (z3, z2);
    }
    swap = bit;
    final a = (x2 + z2) % p;
    final aa = a * a % p;
    final b = (x2 - z2) % p;
    final bb = b * b % p;
    final e = (aa - bb) % p;
    final c = (x3 + z3) % p;
    final d = (x3 - z3) % p;
    final da = d * a % p;
    final cb = c * b % p;
    x3 = (da + cb) * (da + cb) % p;
    z3 = x1 * ((da - cb) * (da - cb) % p) % p;
    x2 = aa * bb % p;
    z2 = e * (aa + a24 * e % p) % p;
  }
  if (swap == 1) {
    (x2, x3) = (x3, x2);
    (z2, z3) = (z3, z2);
  }
  final result = x2 * z2.modPow(p - BigInt.two, p) % p;
  return _encodeLittleEndian(result);
}

BigInt _decodeLittleEndian(List<int> bytes) {
  var value = BigInt.zero;
  for (var i = bytes.length - 1; i >= 0; i--) {
    value = (value << 8) | BigInt.from(bytes[i]);
  }
  return value;
}

List<int> _encodeLittleEndian(BigInt value) {
  final bytes = Uint8List(32);
  var rest = value;
  for (var i = 0; i < 32; i++) {
    bytes[i] = (rest & BigInt.from(0xff)).toInt();
    rest >>= 8;
  }
  return bytes;
}

// ---------------------------------------------------------------------------
// Proton import + persisted exit pool settings
// ---------------------------------------------------------------------------

class ProtonExit {
  final String tag;
  final String label;
  final String region;
  final Map<String, dynamic> endpoint;
  bool enabled;

  ProtonExit({
    required this.tag,
    required this.label,
    required this.region,
    required this.endpoint,
    this.enabled = true,
  });

  Map<String, dynamic> toJson() => {
    'tag': tag,
    'label': label,
    'region': region,
    'endpoint': endpoint,
    'enabled': enabled,
  };

  static ProtonExit? fromJson(Object? json) {
    if (json is! Map || json['endpoint'] is! Map) return null;
    return ProtonExit(
      tag: json['tag']?.toString() ?? '',
      label: json['label']?.toString() ?? 'Proton',
      region: json['region']?.toString() ?? '',
      endpoint: Map<String, dynamic>.from(json['endpoint'] as Map),
      enabled: json['enabled'] != false,
    );
  }
}

/// Guess a Proton exit region from the exported file name
/// (e.g. proton-nl-01.ovpn, wg-US-...conf). '' when unknown.
String guessProtonRegion(String fileName) {
  final detected = detectRegionFromName(
    fileName.replaceAll(RegExp(r'[-_]'), ' '),
  );
  return detected;
}

/// Import a Proton .ovpn or WireGuard .conf. Throws FormatException
/// with a readable reason when the content is neither.
ProtonExit importProtonConfig(
  String content, {
  required String tag,
  String fileName = '',
  String region = '',
  String username = '',
  String password = '',
}) {
  final effectiveRegion = region.isNotEmpty
      ? region.toUpperCase()
      : guessProtonRegion(fileName);
  final label = effectiveRegion.isEmpty ? 'Proton' : 'Proton-$effectiveRegion';
  Map<String, dynamic>? endpoint;
  if (content.contains('[Interface]') || fileName.endsWith('.conf')) {
    endpoint = parseWireguardConf(content, tag: tag);
  }
  endpoint ??= parseOvpn(
    content,
    tag: tag,
    username: username,
    password: password,
  );
  if (endpoint == null) {
    throw const FormatException(
      '无法解析这个配置：需要 Proton 导出的 .ovpn（含证书）或 WireGuard .conf',
    );
  }
  return ProtonExit(
    tag: tag,
    label: label,
    region: effectiveRegion,
    endpoint: endpoint,
  );
}

/// Tag of the MASQUE (usque local SOCKS5) outbound. Excluded from
/// the core urltest group: it must earn traffic through the service
/// -group race, not the core's latency-only auto-select.
const String kMasqueTag = 'warp-masque';

/// sing-box socks outbound pointing at the usque child process.
Map<String, dynamic> masqueSocksOutbound(int port) => {
  'type': 'socks',
  'tag': kMasqueTag,
  'server': '127.0.0.1',
  'server_port': port,
  'version': '5',
};

/// Persisted exit-pool state (local settings only; credentials in
/// here never leave the device except to their own servers).
/// MASQUE credentials are NOT here: usque keeps them in its own
/// config.json under the app-private profile dir (UsqueManager).
class ExitPoolConfig {
  bool homeEnabled = false;
  List<HomeExitSlot> homeSlots = [];
  bool warpFreeEnabled = false;
  WarpDevice? warpFree;
  bool warpTeamEnabled = false;
  WarpDevice? warpTeam;
  String warpTeamName = '';
  List<ProtonExit> protonExits = [];

  /// MASQUE (usque) exit: enabled flag + which registration serves
  /// it (team config preferred once registered) + registration
  /// mirrors for UI (the config files on disk are the truth).
  bool masqueEnabled = false;
  bool masqueUseTeam = false;
  bool masqueFreeRegistered = false;
  bool masqueTeamRegistered = false;

  Map<String, dynamic> toJson() => {
    'home_enabled': homeEnabled,
    'home_slots': homeSlots.map((s) => s.toJson()).toList(),
    'warp_free_enabled': warpFreeEnabled,
    'warp_free': warpFree?.toJson(),
    'warp_team_enabled': warpTeamEnabled,
    'warp_team': warpTeam?.toJson(),
    'warp_team_name': warpTeamName,
    'proton_exits': protonExits.map((p) => p.toJson()).toList(),
    'masque_enabled': masqueEnabled,
    'masque_use_team': masqueUseTeam,
    'masque_free_registered': masqueFreeRegistered,
    'masque_team_registered': masqueTeamRegistered,
  };

  static ExitPoolConfig fromJson(Object? json) {
    final config = ExitPoolConfig();
    if (json is! Map) return config;
    config.homeEnabled = json['home_enabled'] == true;
    config.homeSlots = json['home_slots'] is List
        ? (json['home_slots'] as List)
              .map(HomeExitSlot.fromJson)
              .whereType<HomeExitSlot>()
              .toList()
        : [];
    config.warpFreeEnabled = json['warp_free_enabled'] == true;
    config.warpFree = WarpDevice.fromJson(json['warp_free']);
    config.warpTeamEnabled = json['warp_team_enabled'] == true;
    config.warpTeam = WarpDevice.fromJson(json['warp_team']);
    config.warpTeamName = json['warp_team_name']?.toString() ?? '';
    config.protonExits = json['proton_exits'] is List
        ? (json['proton_exits'] as List)
              .map(ProtonExit.fromJson)
              .whereType<ProtonExit>()
              .toList()
        : [];
    config.masqueEnabled = json['masque_enabled'] == true;
    config.masqueUseTeam = json['masque_use_team'] == true;
    config.masqueFreeRegistered = json['masque_free_registered'] == true;
    config.masqueTeamRegistered = json['masque_team_registered'] == true;
    return config;
  }

  String get masqueLabel => masqueUseTeam ? 'MASQUE（团队）' : 'MASQUE（免费）';

  /// Endpoint maps + candidates for every enabled special exit.
  /// [masquePort] is the live usque SOCKS port (UsqueManager);
  /// without it (process not running) MASQUE is honestly absent
  /// instead of a dead outbound squatting in every group.
  List<({ExitCandidate candidate, Map<String, dynamic> endpoint})>
  enabledExits({int? masquePort}) {
    final result =
        <({ExitCandidate candidate, Map<String, dynamic> endpoint})>[];
    if (homeEnabled) {
      for (final slot in homeSlots) {
        result.add((
          candidate: ExitCandidate(
            tag: slot.tag,
            kind: ExitKind.home,
            label: slot.label,
            region: slot.country,
            latencyMs: slot.latencyMs,
            available: slot.failures < 3,
          ),
          endpoint: slot.endpoint,
        ));
      }
    }
    if (warpFreeEnabled && warpFree != null) {
      for (final exit in warpExitEndpoints(warpFree!, team: false)) {
        result.add((
          candidate: ExitCandidate(
            tag: exit.tag,
            kind: ExitKind.warpFree,
            label: exit.label,
          ),
          endpoint: exit.endpoint,
        ));
      }
    }
    if (warpTeamEnabled && warpTeam != null) {
      for (final exit in warpExitEndpoints(warpTeam!, team: true)) {
        result.add((
          candidate: ExitCandidate(
            tag: exit.tag,
            kind: ExitKind.warpTeam,
            label: exit.label,
          ),
          endpoint: exit.endpoint,
        ));
      }
    }
    for (final proton in protonExits.where((p) => p.enabled)) {
      result.add((
        candidate: ExitCandidate(
          tag: proton.tag,
          kind: ExitKind.proton,
          label: proton.label,
          region: proton.region,
        ),
        endpoint: proton.endpoint,
      ));
    }
    if (masqueEnabled && masquePort != null && masquePort > 0) {
      result.add((
        candidate: ExitCandidate(
          tag: kMasqueTag,
          kind: ExitKind.warpMasque,
          label: masqueLabel,
        ),
        endpoint: masqueSocksOutbound(masquePort),
      ));
    }
    return result;
  }
}
