// ignore_for_file: non_constant_identifier_names, annotate_overrides
// Outbound protocol option models for the OFFICIAL sing-box core.
//
// Field names follow the official sing-box outbound documentation
// (snake_case). Protocols that only exist in the modified KaringX core
// (shadowsocksr, snell, openvpn-client, mieru, sudoku, trusttunnel,
// masque, naive, tor) keep a model so existing profiles can be shown,
// but they are marked unsupported: [SingboxOutboundOptionsBase
// .getRequired] and subscription parsing fail loudly for them instead
// of pretending they can connect.
//
// Models are map-backed: known fields have typed snake_case accessors,
// unknown fields from imported configs are preserved verbatim in
// [SingboxOutboundOptionsBase.extra] so a toJson/fromJson round trip
// does not silently drop options this build does not know about.
import 'package:flutter/widgets.dart';
import 'package:karing/screens/group_item_creator.dart';
import 'package:karing/screens/group_item_options.dart';

enum SingboxOutboundType {
  shadowsocks(name: 'shadowsocks', supported: true),
  shadowsocksr(name: 'shadowsocksr', supported: false),
  shadowtls(name: 'shadowtls', supported: true),
  vmess(name: 'vmess', supported: true),
  vless(name: 'vless', supported: true),
  trojan(name: 'trojan', supported: true),
  socks(name: 'socks', supported: true),
  http(name: 'http', supported: true),
  hysteria(name: 'hysteria', supported: true),
  hysteria2(name: 'hysteria2', supported: true),
  wireguard(name: 'wireguard', supported: true),
  tuic(name: 'tuic', supported: true),
  tor(name: 'tor', supported: false),
  ssh(name: 'ssh', supported: true),
  anytls(name: 'anytls', supported: true),
  naive(name: 'naive', supported: false),
  snell(name: 'snell', supported: false),
  tailscale(name: 'tailscale', supported: true),
  openvpn(name: 'openvpn-client', supported: false),
  mieru(name: 'mieru', supported: false),
  sudoku(name: 'sudoku', supported: false),
  trusttunnel(name: 'trusttunnel', supported: false),
  masque(name: 'masque', supported: false);

  const SingboxOutboundType({required this.name, required this.supported});
  final String name;

  /// Whether the official sing-box core implements this protocol.
  final bool supported;

  static List<String> getNames() =>
      SingboxOutboundType.values.map((e) => e.name).toList();

  static SingboxOutboundType? fromName(String name) {
    for (final e in SingboxOutboundType.values) {
      if (e.name == name) return e;
    }
    return null;
  }

  static bool isSupportedName(String name) =>
      fromName(name)?.supported ?? false;

  static String unsupportedMessage(String name) =>
      '协议 "$name" 官方 sing-box 核心不支持（魔改核心私有协议），'
      '已明确报错而不是假装可用。请换用 vless/vmess/trojan/'
      'shadowsocks/hysteria2/tuic 等官方协议节点。';
}

/// urltest outbound model (official sing-box `urltest`).
class SingboxOutboundUrltest {
  SingboxOutboundUrltest({
    this.type = 'urltest',
    this.tag = '',
    List<String>? outbounds,
    this.url,
    this.interval,
    this.tolerance,
    this.idle_timeout,
    this.interrupt_exist_connections,
  }) : outbounds = outbounds ?? [];

  String type;
  String tag;
  List<String> outbounds;
  String? url;
  String? interval;
  int? tolerance;
  String? idle_timeout;
  bool? interrupt_exist_connections;

  Map<String, dynamic> toJson() => {
    'type': type,
    'tag': tag,
    'outbounds': outbounds,
    if (url != null && url!.isNotEmpty) 'url': url,
    if (interval != null && interval!.isNotEmpty) 'interval': interval,
    if (tolerance != null) 'tolerance': tolerance,
    if (idle_timeout != null && idle_timeout!.isNotEmpty)
      'idle_timeout': idle_timeout,
    if (interrupt_exist_connections != null)
      'interrupt_exist_connections': interrupt_exist_connections,
  };

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) return;
    type = map['type']?.toString() ?? type;
    tag = map['tag']?.toString() ?? tag;
    outbounds = (map['outbounds'] as List? ?? [])
        .map((e) => e.toString())
        .toList();
    url = map['url']?.toString();
    interval = map['interval']?.toString();
    tolerance = (map['tolerance'] as num?)?.toInt();
    idle_timeout = map['idle_timeout']?.toString();
    interrupt_exist_connections = map['interrupt_exist_connections'] as bool?;
  }
}

SingboxOutboundOptionsBase? _newNested(String kind) {
  switch (kind) {
    case 'tls':
      return SingboxOutboundTLSOptions();
    case 'ech':
      return SingboxOutboundECHOptions();
    case 'utls':
      return SingboxOutboundUTLSOptions();
    case 'reality':
      return SingboxOutboundRealityOptions();
    case 'transport':
      return SingboxOutboundTransportOptions();
    case 'multiplex':
      return SingboxOutboundMultiplexOptions();
    case 'brutal':
      return SingboxOutboundMultiplexBrutalOptions();
    case 'udp_over_tcp':
      return SingboxOutboundUDPOverTCPOptions();
    case 'obfs':
      return SingboxOutboundObfsOptions();
    case 'dialer':
      return SingboxOutboundDialerOptions();
  }
  return null;
}

dynamic _convertValue(String kind, dynamic v) {
  if (v == null) return null;
  switch (kind) {
    case 's':
      return v.toString();
    case 'i':
      return v is num ? v.toInt() : int.tryParse(v.toString());
    case 'b':
      return v is bool ? v : v.toString() == 'true';
    case 'ls':
      if (v is List) return v.map((e) => e.toString()).toList();
      return [v.toString()];
    case 'li':
      if (v is List) {
        return v
            .map((e) => e is num ? e.toInt() : int.tryParse(e.toString()))
            .whereType<int>()
            .toList();
      }
      final n = int.tryParse(v.toString());
      return n == null ? <int>[] : [n];
    case 'm':
      if (v is Map) {
        return v.map((k, value) => MapEntry(k.toString(), value));
      }
      return <String, dynamic>{};
    default:
      final nested = _newNested(kind);
      if (nested != null && v is Map) {
        nested.fromJson(v.map((k, value) => MapEntry(k.toString(), value)));
        return nested;
      }
      return v;
  }
}

dynamic _jsonValue(dynamic v) {
  if (v is SingboxOutboundOptionsBase) return v.toJson();
  if (v is Map) {
    return v.map((k, value) => MapEntry(k.toString(), _jsonValue(value)));
  }
  if (v is List) return v.map(_jsonValue).toList();
  return v;
}

bool _isEmptyValue(dynamic v) =>
    v == null ||
    (v is String && v.isEmpty) ||
    (v is List && v.isEmpty) ||
    (v is Map && v.isEmpty);

/// Common map-backed base for every protocol/nested options class.
abstract class SingboxOutboundOptionsBase {
  final Map<String, dynamic> values = {};
  final Map<String, dynamic> extra = {};

  Map<String, String> get fieldKinds;
  String get typeName => '';
  bool get supportedByOfficialCore => true;
  List<String> get requiredFields => const [];

  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;

  void fromJson(Map<String, dynamic>? map) {
    values.clear();
    extra.clear();
    if (map == null) return;
    map.forEach((key, value) {
      final kind = fieldKinds[key];
      if (kind == null) {
        if (key != 'type' && key != 'tag') extra[key] = value;
      } else {
        values[key] = _convertValue(kind, value);
      }
    });
  }

  Map<String, dynamic> toJson() {
    final out = <String, dynamic>{};
    extra.forEach((k, v) {
      if (!_isEmptyValue(v)) out[k] = _jsonValue(v);
    });
    values.forEach((k, v) {
      if (k == 'server_port' && (v == null || v == 0)) return;
      final jv = _jsonValue(v);
      if (!_isEmptyValue(jv)) out[k] = jv;
    });
    // A tls/transport/multiplex block that is not enabled (or has no
    // type) must not be emitted: the core would reject or misread it.
    final tls = out['tls'];
    if (tls is Map && tls['enabled'] != true) out.remove('tls');
    final transport = out['transport'];
    if (transport is Map &&
        (transport['type'] == null || transport['type'].toString().isEmpty)) {
      out.remove('transport');
    }
    final multiplex = out['multiplex'];
    if (multiplex is Map && multiplex['enabled'] != true) {
      out.remove('multiplex');
    }
    return out;
  }

  /// All known fields with placeholder values, for the edit UI.
  Map<String, dynamic> editorTemplate() {
    final out = <String, dynamic>{};
    fieldKinds.forEach((name, kind) {
      switch (kind) {
        case 's':
          out[name] = '';
          break;
        case 'i':
          out[name] = 0;
          break;
        case 'b':
          out[name] = false;
          break;
        case 'ls':
        case 'li':
          out[name] = <dynamic>[];
          break;
        case 'm':
          out[name] = <String, dynamic>{};
          break;
        default:
          out[name] = _newNested(kind)?.editorTemplate() ?? {};
      }
    });
    return out;
  }

  /// Null when usable; otherwise a human-readable reason. Unsupported
  /// (modified-core-only) protocols always report a reason here so the
  /// add/edit flow cannot save them as if they would connect.
  String? getRequired() {
    if (typeName.isNotEmpty && !supportedByOfficialCore) {
      return SingboxOutboundType.unsupportedMessage(typeName);
    }
    for (final field in requiredFields) {
      final v = values[field];
      if (_isEmptyValue(v) || (field == 'server_port' && v == 0)) {
        return '$field is required';
      }
    }
    final port = server_port;
    if (port != null && port != 0 && (port < 1 || port > 65535)) {
      return 'server_port is invalid: $port';
    }
    return null;
  }

  bool isValid() => getRequired() == null;
}

class SingboxOutboundTLSOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundTLSOptions({
    bool? enabled,
    bool? disable_sni,
    String? server_name,
    bool? insecure,
    List<String>? alpn,
    String? min_version,
    String? max_version,
    List<String>? cipher_suites,
    List<String>? certificate,
    String? certificate_path,
    List<String>? certificate_public_key_sha256,
    List<String>? client_certificate,
    String? client_certificate_path,
    List<String>? client_key,
    String? client_key_path,
    bool? fragment,
    String? fragment_fallback_delay,
    bool? record_fragment,
    SingboxOutboundECHOptions? ech,
    SingboxOutboundUTLSOptions? utls,
    SingboxOutboundRealityOptions? reality,
  }) {
    if (enabled != null) values['enabled'] = enabled;
    if (disable_sni != null) values['disable_sni'] = disable_sni;
    if (server_name != null) values['server_name'] = server_name;
    if (insecure != null) values['insecure'] = insecure;
    if (alpn != null) values['alpn'] = alpn;
    if (min_version != null) values['min_version'] = min_version;
    if (max_version != null) values['max_version'] = max_version;
    if (cipher_suites != null) values['cipher_suites'] = cipher_suites;
    if (certificate != null) values['certificate'] = certificate;
    if (certificate_path != null) values['certificate_path'] = certificate_path;
    if (certificate_public_key_sha256 != null)
      values['certificate_public_key_sha256'] = certificate_public_key_sha256;
    if (client_certificate != null)
      values['client_certificate'] = client_certificate;
    if (client_certificate_path != null)
      values['client_certificate_path'] = client_certificate_path;
    if (client_key != null) values['client_key'] = client_key;
    if (client_key_path != null) values['client_key_path'] = client_key_path;
    if (fragment != null) values['fragment'] = fragment;
    if (fragment_fallback_delay != null)
      values['fragment_fallback_delay'] = fragment_fallback_delay;
    if (record_fragment != null) values['record_fragment'] = record_fragment;
    if (ech != null) values['ech'] = ech;
    if (utls != null) values['utls'] = utls;
    if (reality != null) values['reality'] = reality;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'enabled': 'b',
    'disable_sni': 'b',
    'server_name': 's',
    'insecure': 'b',
    'alpn': 'ls',
    'min_version': 's',
    'max_version': 's',
    'cipher_suites': 'ls',
    'certificate': 'ls',
    'certificate_path': 's',
    'certificate_public_key_sha256': 'ls',
    'client_certificate': 'ls',
    'client_certificate_path': 's',
    'client_key': 'ls',
    'client_key_path': 's',
    'fragment': 'b',
    'fragment_fallback_delay': 's',
    'record_fragment': 'b',
    'ech': 'ech',
    'utls': 'utls',
    'reality': 'reality',
  };
  bool? get enabled => values['enabled'] as bool?;
  set enabled(bool? v) => values['enabled'] = v;
  bool? get disable_sni => values['disable_sni'] as bool?;
  set disable_sni(bool? v) => values['disable_sni'] = v;
  String? get server_name => values['server_name'] as String?;
  set server_name(String? v) => values['server_name'] = v;
  bool? get insecure => values['insecure'] as bool?;
  set insecure(bool? v) => values['insecure'] = v;
  List<String>? get alpn => values['alpn'] as List<String>?;
  set alpn(List<String>? v) => values['alpn'] = v;
  String? get min_version => values['min_version'] as String?;
  set min_version(String? v) => values['min_version'] = v;
  String? get max_version => values['max_version'] as String?;
  set max_version(String? v) => values['max_version'] = v;
  List<String>? get cipher_suites => values['cipher_suites'] as List<String>?;
  set cipher_suites(List<String>? v) => values['cipher_suites'] = v;
  List<String>? get certificate => values['certificate'] as List<String>?;
  set certificate(List<String>? v) => values['certificate'] = v;
  String? get certificate_path => values['certificate_path'] as String?;
  set certificate_path(String? v) => values['certificate_path'] = v;
  List<String>? get certificate_public_key_sha256 =>
      values['certificate_public_key_sha256'] as List<String>?;
  set certificate_public_key_sha256(List<String>? v) =>
      values['certificate_public_key_sha256'] = v;
  List<String>? get client_certificate =>
      values['client_certificate'] as List<String>?;
  set client_certificate(List<String>? v) => values['client_certificate'] = v;
  String? get client_certificate_path =>
      values['client_certificate_path'] as String?;
  set client_certificate_path(String? v) =>
      values['client_certificate_path'] = v;
  List<String>? get client_key => values['client_key'] as List<String>?;
  set client_key(List<String>? v) => values['client_key'] = v;
  String? get client_key_path => values['client_key_path'] as String?;
  set client_key_path(String? v) => values['client_key_path'] = v;
  bool? get fragment => values['fragment'] as bool?;
  set fragment(bool? v) => values['fragment'] = v;
  String? get fragment_fallback_delay =>
      values['fragment_fallback_delay'] as String?;
  set fragment_fallback_delay(String? v) =>
      values['fragment_fallback_delay'] = v;
  bool? get record_fragment => values['record_fragment'] as bool?;
  set record_fragment(bool? v) => values['record_fragment'] = v;
  SingboxOutboundECHOptions? get ech =>
      values['ech'] as SingboxOutboundECHOptions?;
  set ech(SingboxOutboundECHOptions? v) => values['ech'] = v;
  SingboxOutboundUTLSOptions? get utls =>
      values['utls'] as SingboxOutboundUTLSOptions?;
  set utls(SingboxOutboundUTLSOptions? v) => values['utls'] = v;
  SingboxOutboundRealityOptions? get reality =>
      values['reality'] as SingboxOutboundRealityOptions?;
  set reality(SingboxOutboundRealityOptions? v) => values['reality'] = v;
}

class SingboxOutboundECHOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundECHOptions({
    bool? enabled,
    List<String>? config,
    String? config_path,
  }) {
    if (enabled != null) values['enabled'] = enabled;
    if (config != null) values['config'] = config;
    if (config_path != null) values['config_path'] = config_path;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'enabled': 'b',
    'config': 'ls',
    'config_path': 's',
  };
  bool? get enabled => values['enabled'] as bool?;
  set enabled(bool? v) => values['enabled'] = v;
  List<String>? get config => values['config'] as List<String>?;
  set config(List<String>? v) => values['config'] = v;
  String? get config_path => values['config_path'] as String?;
  set config_path(String? v) => values['config_path'] = v;
}

class SingboxOutboundUTLSOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundUTLSOptions({bool? enabled, String? fingerprint}) {
    if (enabled != null) values['enabled'] = enabled;
    if (fingerprint != null) values['fingerprint'] = fingerprint;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'enabled': 'b',
    'fingerprint': 's',
  };
  bool? get enabled => values['enabled'] as bool?;
  set enabled(bool? v) => values['enabled'] = v;
  String? get fingerprint => values['fingerprint'] as String?;
  set fingerprint(String? v) => values['fingerprint'] = v;
}

class SingboxOutboundRealityOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundRealityOptions({
    bool? enabled,
    String? public_key,
    String? short_id,
  }) {
    if (enabled != null) values['enabled'] = enabled;
    if (public_key != null) values['public_key'] = public_key;
    if (short_id != null) values['short_id'] = short_id;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'enabled': 'b',
    'public_key': 's',
    'short_id': 's',
  };
  bool? get enabled => values['enabled'] as bool?;
  set enabled(bool? v) => values['enabled'] = v;
  String? get public_key => values['public_key'] as String?;
  set public_key(String? v) => values['public_key'] = v;
  String? get short_id => values['short_id'] as String?;
  set short_id(String? v) => values['short_id'] = v;
}

class SingboxOutboundTransportOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundTransportOptions({
    String? type,
    String? host,
    String? path,
    Map<String, dynamic>? headers,
    int? max_early_data,
    String? early_data_header_name,
    String? service_name,
    String? idle_timeout,
    String? ping_timeout,
    bool? permit_without_stream,
    String? method,
  }) {
    if (type != null) values['type'] = type;
    if (host != null) values['host'] = host;
    if (path != null) values['path'] = path;
    if (headers != null) values['headers'] = headers;
    if (max_early_data != null) values['max_early_data'] = max_early_data;
    if (early_data_header_name != null)
      values['early_data_header_name'] = early_data_header_name;
    if (service_name != null) values['service_name'] = service_name;
    if (idle_timeout != null) values['idle_timeout'] = idle_timeout;
    if (ping_timeout != null) values['ping_timeout'] = ping_timeout;
    if (permit_without_stream != null)
      values['permit_without_stream'] = permit_without_stream;
    if (method != null) values['method'] = method;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'type': 's',
    'host': 's',
    'path': 's',
    'headers': 'm',
    'max_early_data': 'i',
    'early_data_header_name': 's',
    'service_name': 's',
    'idle_timeout': 's',
    'ping_timeout': 's',
    'permit_without_stream': 'b',
    'method': 's',
  };
  String? get type => values['type'] as String?;
  set type(String? v) => values['type'] = v;
  String? get host => values['host'] as String?;
  set host(String? v) => values['host'] = v;
  String? get path => values['path'] as String?;
  set path(String? v) => values['path'] = v;
  Map<String, dynamic>? get headers =>
      values['headers'] as Map<String, dynamic>?;
  set headers(Map<String, dynamic>? v) => values['headers'] = v;
  int? get max_early_data => values['max_early_data'] as int?;
  set max_early_data(int? v) => values['max_early_data'] = v;
  String? get early_data_header_name =>
      values['early_data_header_name'] as String?;
  set early_data_header_name(String? v) => values['early_data_header_name'] = v;
  String? get service_name => values['service_name'] as String?;
  set service_name(String? v) => values['service_name'] = v;
  String? get idle_timeout => values['idle_timeout'] as String?;
  set idle_timeout(String? v) => values['idle_timeout'] = v;
  String? get ping_timeout => values['ping_timeout'] as String?;
  set ping_timeout(String? v) => values['ping_timeout'] = v;
  bool? get permit_without_stream => values['permit_without_stream'] as bool?;
  set permit_without_stream(bool? v) => values['permit_without_stream'] = v;
  String? get method => values['method'] as String?;
  set method(String? v) => values['method'] = v;
}

class SingboxOutboundMultiplexOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundMultiplexOptions({
    bool? enabled,
    String? protocol,
    int? max_connections,
    int? min_streams,
    int? max_streams,
    bool? padding,
    SingboxOutboundMultiplexBrutalOptions? brutal,
  }) {
    if (enabled != null) values['enabled'] = enabled;
    if (protocol != null) values['protocol'] = protocol;
    if (max_connections != null) values['max_connections'] = max_connections;
    if (min_streams != null) values['min_streams'] = min_streams;
    if (max_streams != null) values['max_streams'] = max_streams;
    if (padding != null) values['padding'] = padding;
    if (brutal != null) values['brutal'] = brutal;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'enabled': 'b',
    'protocol': 's',
    'max_connections': 'i',
    'min_streams': 'i',
    'max_streams': 'i',
    'padding': 'b',
    'brutal': 'brutal',
  };
  bool? get enabled => values['enabled'] as bool?;
  set enabled(bool? v) => values['enabled'] = v;
  String? get protocol => values['protocol'] as String?;
  set protocol(String? v) => values['protocol'] = v;
  int? get max_connections => values['max_connections'] as int?;
  set max_connections(int? v) => values['max_connections'] = v;
  int? get min_streams => values['min_streams'] as int?;
  set min_streams(int? v) => values['min_streams'] = v;
  int? get max_streams => values['max_streams'] as int?;
  set max_streams(int? v) => values['max_streams'] = v;
  bool? get padding => values['padding'] as bool?;
  set padding(bool? v) => values['padding'] = v;
  SingboxOutboundMultiplexBrutalOptions? get brutal =>
      values['brutal'] as SingboxOutboundMultiplexBrutalOptions?;
  set brutal(SingboxOutboundMultiplexBrutalOptions? v) => values['brutal'] = v;
}

class SingboxOutboundMultiplexBrutalOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundMultiplexBrutalOptions({
    bool? enabled,
    int? up_mbps,
    int? down_mbps,
  }) {
    if (enabled != null) values['enabled'] = enabled;
    if (up_mbps != null) values['up_mbps'] = up_mbps;
    if (down_mbps != null) values['down_mbps'] = down_mbps;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'enabled': 'b',
    'up_mbps': 'i',
    'down_mbps': 'i',
  };
  bool? get enabled => values['enabled'] as bool?;
  set enabled(bool? v) => values['enabled'] = v;
  int? get up_mbps => values['up_mbps'] as int?;
  set up_mbps(int? v) => values['up_mbps'] = v;
  int? get down_mbps => values['down_mbps'] as int?;
  set down_mbps(int? v) => values['down_mbps'] = v;

  static SingboxOutboundMultiplexBrutalOptions? fromJsonStatic(
    Map<String, dynamic>? map,
  ) {
    if (map == null) return null;
    final o = SingboxOutboundMultiplexBrutalOptions();
    o.fromJson(map);
    return o;
  }

  Future<List<GroupItem>> getWidgetOptions(
    BuildContext context,
    SetStateCallback? setstate,
  ) async {
    return SingboxOutboundOptions.editorOptions(
      template: editorTemplate(),
      current: toJson(),
      onChanged: (map) => fromJson(map),
    );
  }
}

class SingboxOutboundUDPOverTCPOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundUDPOverTCPOptions({bool? enabled, int? version}) {
    if (enabled != null) values['enabled'] = enabled;
    if (version != null) values['version'] = version;
  }
  @override
  Map<String, String> get fieldKinds => const {'enabled': 'b', 'version': 'i'};
  bool? get enabled => values['enabled'] as bool?;
  set enabled(bool? v) => values['enabled'] = v;
  int? get version => values['version'] as int?;
  set version(int? v) => values['version'] = v;
}

class SingboxOutboundObfsOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundObfsOptions({String? type, String? password}) {
    if (type != null) values['type'] = type;
    if (password != null) values['password'] = password;
  }
  @override
  Map<String, String> get fieldKinds => const {'type': 's', 'password': 's'};
  String? get type => values['type'] as String?;
  set type(String? v) => values['type'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
}

class SingboxOutboundDialerOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundDialerOptions({
    String? detour,
    String? bind_interface,
    String? inet4_bind_address,
    String? inet6_bind_address,
    bool? bind_address_no_port,
    int? routing_mark,
    bool? reuse_addr,
    String? netns,
    String? connect_timeout,
    bool? tcp_fast_open,
    bool? tcp_multi_path,
    bool? udp_fragment,
    String? domain_strategy,
    String? network_strategy,
    List<String>? network_type,
    List<String>? fallback_network_type,
    String? fallback_delay,
  }) {
    if (detour != null) values['detour'] = detour;
    if (bind_interface != null) values['bind_interface'] = bind_interface;
    if (inet4_bind_address != null)
      values['inet4_bind_address'] = inet4_bind_address;
    if (inet6_bind_address != null)
      values['inet6_bind_address'] = inet6_bind_address;
    if (bind_address_no_port != null)
      values['bind_address_no_port'] = bind_address_no_port;
    if (routing_mark != null) values['routing_mark'] = routing_mark;
    if (reuse_addr != null) values['reuse_addr'] = reuse_addr;
    if (netns != null) values['netns'] = netns;
    if (connect_timeout != null) values['connect_timeout'] = connect_timeout;
    if (tcp_fast_open != null) values['tcp_fast_open'] = tcp_fast_open;
    if (tcp_multi_path != null) values['tcp_multi_path'] = tcp_multi_path;
    if (udp_fragment != null) values['udp_fragment'] = udp_fragment;
    if (domain_strategy != null) values['domain_strategy'] = domain_strategy;
    if (network_strategy != null) values['network_strategy'] = network_strategy;
    if (network_type != null) values['network_type'] = network_type;
    if (fallback_network_type != null)
      values['fallback_network_type'] = fallback_network_type;
    if (fallback_delay != null) values['fallback_delay'] = fallback_delay;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'detour': 's',
    'bind_interface': 's',
    'inet4_bind_address': 's',
    'inet6_bind_address': 's',
    'bind_address_no_port': 'b',
    'routing_mark': 'i',
    'reuse_addr': 'b',
    'netns': 's',
    'connect_timeout': 's',
    'tcp_fast_open': 'b',
    'tcp_multi_path': 'b',
    'udp_fragment': 'b',
    'domain_strategy': 's',
    'network_strategy': 's',
    'network_type': 'ls',
    'fallback_network_type': 'ls',
    'fallback_delay': 's',
  };
  String? get detour => values['detour'] as String?;
  set detour(String? v) => values['detour'] = v;
  String? get bind_interface => values['bind_interface'] as String?;
  set bind_interface(String? v) => values['bind_interface'] = v;
  String? get inet4_bind_address => values['inet4_bind_address'] as String?;
  set inet4_bind_address(String? v) => values['inet4_bind_address'] = v;
  String? get inet6_bind_address => values['inet6_bind_address'] as String?;
  set inet6_bind_address(String? v) => values['inet6_bind_address'] = v;
  bool? get bind_address_no_port => values['bind_address_no_port'] as bool?;
  set bind_address_no_port(bool? v) => values['bind_address_no_port'] = v;
  int? get routing_mark => values['routing_mark'] as int?;
  set routing_mark(int? v) => values['routing_mark'] = v;
  bool? get reuse_addr => values['reuse_addr'] as bool?;
  set reuse_addr(bool? v) => values['reuse_addr'] = v;
  String? get netns => values['netns'] as String?;
  set netns(String? v) => values['netns'] = v;
  String? get connect_timeout => values['connect_timeout'] as String?;
  set connect_timeout(String? v) => values['connect_timeout'] = v;
  bool? get tcp_fast_open => values['tcp_fast_open'] as bool?;
  set tcp_fast_open(bool? v) => values['tcp_fast_open'] = v;
  bool? get tcp_multi_path => values['tcp_multi_path'] as bool?;
  set tcp_multi_path(bool? v) => values['tcp_multi_path'] = v;
  bool? get udp_fragment => values['udp_fragment'] as bool?;
  set udp_fragment(bool? v) => values['udp_fragment'] = v;
  String? get domain_strategy => values['domain_strategy'] as String?;
  set domain_strategy(String? v) => values['domain_strategy'] = v;
  String? get network_strategy => values['network_strategy'] as String?;
  set network_strategy(String? v) => values['network_strategy'] = v;
  List<String>? get network_type => values['network_type'] as List<String>?;
  set network_type(List<String>? v) => values['network_type'] = v;
  List<String>? get fallback_network_type =>
      values['fallback_network_type'] as List<String>?;
  set fallback_network_type(List<String>? v) =>
      values['fallback_network_type'] = v;
  String? get fallback_delay => values['fallback_delay'] as String?;
  set fallback_delay(String? v) => values['fallback_delay'] = v;
}

class SingboxOutboundShadowsocksOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundShadowsocksOptions({
    String? server,
    int? server_port,
    String? method,
    String? password,
    String? plugin,
    String? plugin_opts,
    String? network,
    SingboxOutboundUDPOverTCPOptions? udp_over_tcp,
    SingboxOutboundMultiplexOptions? multiplex,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (method != null) values['method'] = method;
    if (password != null) values['password'] = password;
    if (plugin != null) values['plugin'] = plugin;
    if (plugin_opts != null) values['plugin_opts'] = plugin_opts;
    if (network != null) values['network'] = network;
    if (udp_over_tcp != null) values['udp_over_tcp'] = udp_over_tcp;
    if (multiplex != null) values['multiplex'] = multiplex;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'method': 's',
    'password': 's',
    'plugin': 's',
    'plugin_opts': 's',
    'network': 's',
    'udp_over_tcp': 'udp_over_tcp',
    'multiplex': 'multiplex',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get method => values['method'] as String?;
  set method(String? v) => values['method'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  String? get plugin => values['plugin'] as String?;
  set plugin(String? v) => values['plugin'] = v;
  String? get plugin_opts => values['plugin_opts'] as String?;
  set plugin_opts(String? v) => values['plugin_opts'] = v;
  String? get network => values['network'] as String?;
  set network(String? v) => values['network'] = v;
  SingboxOutboundUDPOverTCPOptions? get udp_over_tcp =>
      values['udp_over_tcp'] as SingboxOutboundUDPOverTCPOptions?;
  set udp_over_tcp(SingboxOutboundUDPOverTCPOptions? v) =>
      values['udp_over_tcp'] = v;
  SingboxOutboundMultiplexOptions? get multiplex =>
      values['multiplex'] as SingboxOutboundMultiplexOptions?;
  set multiplex(SingboxOutboundMultiplexOptions? v) => values['multiplex'] = v;

  @override
  String get typeName => 'shadowsocks';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const [
    'server',
    'server_port',
    'method',
    'password',
  ];
}

class SingboxOutboundShadowsocksROptions extends SingboxOutboundOptionsBase {
  SingboxOutboundShadowsocksROptions({
    String? server,
    int? server_port,
    String? method,
    String? password,
    String? obfs,
    String? obfs_param,
    String? protocol,
    String? protocol_param,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (method != null) values['method'] = method;
    if (password != null) values['password'] = password;
    if (obfs != null) values['obfs'] = obfs;
    if (obfs_param != null) values['obfs_param'] = obfs_param;
    if (protocol != null) values['protocol'] = protocol;
    if (protocol_param != null) values['protocol_param'] = protocol_param;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'method': 's',
    'password': 's',
    'obfs': 's',
    'obfs_param': 's',
    'protocol': 's',
    'protocol_param': 's',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get method => values['method'] as String?;
  set method(String? v) => values['method'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  String? get obfs => values['obfs'] as String?;
  set obfs(String? v) => values['obfs'] = v;
  String? get obfs_param => values['obfs_param'] as String?;
  set obfs_param(String? v) => values['obfs_param'] = v;
  String? get protocol => values['protocol'] as String?;
  set protocol(String? v) => values['protocol'] = v;
  String? get protocol_param => values['protocol_param'] as String?;
  set protocol_param(String? v) => values['protocol_param'] = v;

  @override
  String get typeName => 'shadowsocksr';
  @override
  bool get supportedByOfficialCore => false;
  @override
  List<String> get requiredFields => const [
    'server',
    'server_port',
    'method',
    'password',
  ];
}

class SingboxOutboundShadowTLSOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundShadowTLSOptions({
    String? server,
    int? server_port,
    int? version,
    String? password,
    SingboxOutboundTLSOptions? tls,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (version != null) values['version'] = version;
    if (password != null) values['password'] = password;
    if (tls != null) values['tls'] = tls;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'version': 'i',
    'password': 's',
    'tls': 'tls',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  int? get version => values['version'] as int?;
  set version(int? v) => values['version'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;

  @override
  String get typeName => 'shadowtls';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const [
    'server',
    'server_port',
    'password',
  ];
}

class SingboxOutboundVMessOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundVMessOptions({
    String? server,
    int? server_port,
    String? uuid,
    String? security,
    int? alter_id,
    bool? global_padding,
    bool? authenticated_length,
    String? network,
    String? packet_encoding,
    SingboxOutboundTLSOptions? tls,
    SingboxOutboundTransportOptions? transport,
    SingboxOutboundMultiplexOptions? multiplex,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (uuid != null) values['uuid'] = uuid;
    if (security != null) values['security'] = security;
    if (alter_id != null) values['alter_id'] = alter_id;
    if (global_padding != null) values['global_padding'] = global_padding;
    if (authenticated_length != null)
      values['authenticated_length'] = authenticated_length;
    if (network != null) values['network'] = network;
    if (packet_encoding != null) values['packet_encoding'] = packet_encoding;
    if (tls != null) values['tls'] = tls;
    if (transport != null) values['transport'] = transport;
    if (multiplex != null) values['multiplex'] = multiplex;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'uuid': 's',
    'security': 's',
    'alter_id': 'i',
    'global_padding': 'b',
    'authenticated_length': 'b',
    'network': 's',
    'packet_encoding': 's',
    'tls': 'tls',
    'transport': 'transport',
    'multiplex': 'multiplex',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get uuid => values['uuid'] as String?;
  set uuid(String? v) => values['uuid'] = v;
  String? get security => values['security'] as String?;
  set security(String? v) => values['security'] = v;
  int? get alter_id => values['alter_id'] as int?;
  set alter_id(int? v) => values['alter_id'] = v;
  bool? get global_padding => values['global_padding'] as bool?;
  set global_padding(bool? v) => values['global_padding'] = v;
  bool? get authenticated_length => values['authenticated_length'] as bool?;
  set authenticated_length(bool? v) => values['authenticated_length'] = v;
  String? get network => values['network'] as String?;
  set network(String? v) => values['network'] = v;
  String? get packet_encoding => values['packet_encoding'] as String?;
  set packet_encoding(String? v) => values['packet_encoding'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;
  SingboxOutboundTransportOptions? get transport =>
      values['transport'] as SingboxOutboundTransportOptions?;
  set transport(SingboxOutboundTransportOptions? v) => values['transport'] = v;
  SingboxOutboundMultiplexOptions? get multiplex =>
      values['multiplex'] as SingboxOutboundMultiplexOptions?;
  set multiplex(SingboxOutboundMultiplexOptions? v) => values['multiplex'] = v;

  @override
  String get typeName => 'vmess';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const ['server', 'server_port', 'uuid'];
}

class SingboxOutboundVLESSOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundVLESSOptions({
    String? server,
    int? server_port,
    String? uuid,
    String? flow,
    String? network,
    String? packet_encoding,
    SingboxOutboundTLSOptions? tls,
    SingboxOutboundTransportOptions? transport,
    SingboxOutboundMultiplexOptions? multiplex,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (uuid != null) values['uuid'] = uuid;
    if (flow != null) values['flow'] = flow;
    if (network != null) values['network'] = network;
    if (packet_encoding != null) values['packet_encoding'] = packet_encoding;
    if (tls != null) values['tls'] = tls;
    if (transport != null) values['transport'] = transport;
    if (multiplex != null) values['multiplex'] = multiplex;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'uuid': 's',
    'flow': 's',
    'network': 's',
    'packet_encoding': 's',
    'tls': 'tls',
    'transport': 'transport',
    'multiplex': 'multiplex',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get uuid => values['uuid'] as String?;
  set uuid(String? v) => values['uuid'] = v;
  String? get flow => values['flow'] as String?;
  set flow(String? v) => values['flow'] = v;
  String? get network => values['network'] as String?;
  set network(String? v) => values['network'] = v;
  String? get packet_encoding => values['packet_encoding'] as String?;
  set packet_encoding(String? v) => values['packet_encoding'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;
  SingboxOutboundTransportOptions? get transport =>
      values['transport'] as SingboxOutboundTransportOptions?;
  set transport(SingboxOutboundTransportOptions? v) => values['transport'] = v;
  SingboxOutboundMultiplexOptions? get multiplex =>
      values['multiplex'] as SingboxOutboundMultiplexOptions?;
  set multiplex(SingboxOutboundMultiplexOptions? v) => values['multiplex'] = v;

  @override
  String get typeName => 'vless';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const ['server', 'server_port', 'uuid'];
}

class SingboxOutboundTrojanOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundTrojanOptions({
    String? server,
    int? server_port,
    String? password,
    String? network,
    SingboxOutboundTLSOptions? tls,
    SingboxOutboundTransportOptions? transport,
    SingboxOutboundMultiplexOptions? multiplex,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (password != null) values['password'] = password;
    if (network != null) values['network'] = network;
    if (tls != null) values['tls'] = tls;
    if (transport != null) values['transport'] = transport;
    if (multiplex != null) values['multiplex'] = multiplex;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'password': 's',
    'network': 's',
    'tls': 'tls',
    'transport': 'transport',
    'multiplex': 'multiplex',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  String? get network => values['network'] as String?;
  set network(String? v) => values['network'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;
  SingboxOutboundTransportOptions? get transport =>
      values['transport'] as SingboxOutboundTransportOptions?;
  set transport(SingboxOutboundTransportOptions? v) => values['transport'] = v;
  SingboxOutboundMultiplexOptions? get multiplex =>
      values['multiplex'] as SingboxOutboundMultiplexOptions?;
  set multiplex(SingboxOutboundMultiplexOptions? v) => values['multiplex'] = v;

  @override
  String get typeName => 'trojan';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const [
    'server',
    'server_port',
    'password',
  ];
}

class SingboxOutboundSocksOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundSocksOptions({
    String? server,
    int? server_port,
    String? version,
    String? username,
    String? password,
    String? network,
    SingboxOutboundUDPOverTCPOptions? udp_over_tcp,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (version != null) values['version'] = version;
    if (username != null) values['username'] = username;
    if (password != null) values['password'] = password;
    if (network != null) values['network'] = network;
    if (udp_over_tcp != null) values['udp_over_tcp'] = udp_over_tcp;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'version': 's',
    'username': 's',
    'password': 's',
    'network': 's',
    'udp_over_tcp': 'udp_over_tcp',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get version => values['version'] as String?;
  set version(String? v) => values['version'] = v;
  String? get username => values['username'] as String?;
  set username(String? v) => values['username'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  String? get network => values['network'] as String?;
  set network(String? v) => values['network'] = v;
  SingboxOutboundUDPOverTCPOptions? get udp_over_tcp =>
      values['udp_over_tcp'] as SingboxOutboundUDPOverTCPOptions?;
  set udp_over_tcp(SingboxOutboundUDPOverTCPOptions? v) =>
      values['udp_over_tcp'] = v;

  @override
  String get typeName => 'socks';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const ['server', 'server_port'];
}

class SingboxOutboundHTTPOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundHTTPOptions({
    String? server,
    int? server_port,
    String? username,
    String? password,
    String? path,
    Map<String, dynamic>? headers,
    SingboxOutboundTLSOptions? tls,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (username != null) values['username'] = username;
    if (password != null) values['password'] = password;
    if (path != null) values['path'] = path;
    if (headers != null) values['headers'] = headers;
    if (tls != null) values['tls'] = tls;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'username': 's',
    'password': 's',
    'path': 's',
    'headers': 'm',
    'tls': 'tls',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get username => values['username'] as String?;
  set username(String? v) => values['username'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  String? get path => values['path'] as String?;
  set path(String? v) => values['path'] = v;
  Map<String, dynamic>? get headers =>
      values['headers'] as Map<String, dynamic>?;
  set headers(Map<String, dynamic>? v) => values['headers'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;

  @override
  String get typeName => 'http';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const ['server', 'server_port'];
}

class SingboxOutboundHysteriaOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundHysteriaOptions({
    String? server,
    int? server_port,
    List<String>? server_ports,
    String? hop_interval,
    int? up_mbps,
    int? down_mbps,
    String? obfs,
    String? password,
    String? auth,
    String? auth_str,
    int? recv_window_conn,
    int? recv_window,
    bool? disable_mtu_discovery,
    String? network,
    SingboxOutboundTLSOptions? tls,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (server_ports != null) values['server_ports'] = server_ports;
    if (hop_interval != null) values['hop_interval'] = hop_interval;
    if (up_mbps != null) values['up_mbps'] = up_mbps;
    if (down_mbps != null) values['down_mbps'] = down_mbps;
    if (obfs != null) values['obfs'] = obfs;
    if (password != null) values['password'] = password;
    if (auth != null) values['auth'] = auth;
    if (auth_str != null) values['auth_str'] = auth_str;
    if (recv_window_conn != null) values['recv_window_conn'] = recv_window_conn;
    if (recv_window != null) values['recv_window'] = recv_window;
    if (disable_mtu_discovery != null)
      values['disable_mtu_discovery'] = disable_mtu_discovery;
    if (network != null) values['network'] = network;
    if (tls != null) values['tls'] = tls;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'server_ports': 'ls',
    'hop_interval': 's',
    'up_mbps': 'i',
    'down_mbps': 'i',
    'obfs': 's',
    'password': 's',
    'auth': 's',
    'auth_str': 's',
    'recv_window_conn': 'i',
    'recv_window': 'i',
    'disable_mtu_discovery': 'b',
    'network': 's',
    'tls': 'tls',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  List<String>? get server_ports => values['server_ports'] as List<String>?;
  set server_ports(List<String>? v) => values['server_ports'] = v;
  String? get hop_interval => values['hop_interval'] as String?;
  set hop_interval(String? v) => values['hop_interval'] = v;
  int? get up_mbps => values['up_mbps'] as int?;
  set up_mbps(int? v) => values['up_mbps'] = v;
  int? get down_mbps => values['down_mbps'] as int?;
  set down_mbps(int? v) => values['down_mbps'] = v;
  String? get obfs => values['obfs'] as String?;
  set obfs(String? v) => values['obfs'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  String? get auth => values['auth'] as String?;
  set auth(String? v) => values['auth'] = v;
  String? get auth_str => values['auth_str'] as String?;
  set auth_str(String? v) => values['auth_str'] = v;
  int? get recv_window_conn => values['recv_window_conn'] as int?;
  set recv_window_conn(int? v) => values['recv_window_conn'] = v;
  int? get recv_window => values['recv_window'] as int?;
  set recv_window(int? v) => values['recv_window'] = v;
  bool? get disable_mtu_discovery => values['disable_mtu_discovery'] as bool?;
  set disable_mtu_discovery(bool? v) => values['disable_mtu_discovery'] = v;
  String? get network => values['network'] as String?;
  set network(String? v) => values['network'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;

  @override
  String get typeName => 'hysteria';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const ['server', 'server_port'];
}

class SingboxOutboundHysteria2Options extends SingboxOutboundOptionsBase {
  SingboxOutboundHysteria2Options({
    String? server,
    int? server_port,
    List<String>? server_ports,
    String? hop_interval,
    int? up_mbps,
    int? down_mbps,
    SingboxOutboundObfsOptions? obfs,
    String? password,
    String? network,
    String? bbr_profile,
    SingboxOutboundTLSOptions? tls,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (server_ports != null) values['server_ports'] = server_ports;
    if (hop_interval != null) values['hop_interval'] = hop_interval;
    if (up_mbps != null) values['up_mbps'] = up_mbps;
    if (down_mbps != null) values['down_mbps'] = down_mbps;
    if (obfs != null) values['obfs'] = obfs;
    if (password != null) values['password'] = password;
    if (network != null) values['network'] = network;
    if (bbr_profile != null) values['bbr_profile'] = bbr_profile;
    if (tls != null) values['tls'] = tls;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'server_ports': 'ls',
    'hop_interval': 's',
    'up_mbps': 'i',
    'down_mbps': 'i',
    'obfs': 'obfs',
    'password': 's',
    'network': 's',
    'bbr_profile': 's',
    'tls': 'tls',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  List<String>? get server_ports => values['server_ports'] as List<String>?;
  set server_ports(List<String>? v) => values['server_ports'] = v;
  String? get hop_interval => values['hop_interval'] as String?;
  set hop_interval(String? v) => values['hop_interval'] = v;
  int? get up_mbps => values['up_mbps'] as int?;
  set up_mbps(int? v) => values['up_mbps'] = v;
  int? get down_mbps => values['down_mbps'] as int?;
  set down_mbps(int? v) => values['down_mbps'] = v;
  SingboxOutboundObfsOptions? get obfs =>
      values['obfs'] as SingboxOutboundObfsOptions?;
  set obfs(SingboxOutboundObfsOptions? v) => values['obfs'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  String? get network => values['network'] as String?;
  set network(String? v) => values['network'] = v;
  String? get bbr_profile => values['bbr_profile'] as String?;
  set bbr_profile(String? v) => values['bbr_profile'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;

  @override
  String get typeName => 'hysteria2';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const [
    'server',
    'server_port',
    'password',
  ];
}

class SingboxOutboundWireGuardOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundWireGuardOptions({
    String? server,
    int? server_port,
    List<String>? local_address,
    String? private_key,
    String? peer_public_key,
    String? pre_shared_key,
    List<int>? reserved,
    int? mtu,
    int? workers,
    String? network,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (local_address != null) values['local_address'] = local_address;
    if (private_key != null) values['private_key'] = private_key;
    if (peer_public_key != null) values['peer_public_key'] = peer_public_key;
    if (pre_shared_key != null) values['pre_shared_key'] = pre_shared_key;
    if (reserved != null) values['reserved'] = reserved;
    if (mtu != null) values['mtu'] = mtu;
    if (workers != null) values['workers'] = workers;
    if (network != null) values['network'] = network;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'local_address': 'ls',
    'private_key': 's',
    'peer_public_key': 's',
    'pre_shared_key': 's',
    'reserved': 'li',
    'mtu': 'i',
    'workers': 'i',
    'network': 's',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  List<String>? get local_address => values['local_address'] as List<String>?;
  set local_address(List<String>? v) => values['local_address'] = v;
  String? get private_key => values['private_key'] as String?;
  set private_key(String? v) => values['private_key'] = v;
  String? get peer_public_key => values['peer_public_key'] as String?;
  set peer_public_key(String? v) => values['peer_public_key'] = v;
  String? get pre_shared_key => values['pre_shared_key'] as String?;
  set pre_shared_key(String? v) => values['pre_shared_key'] = v;
  List<int>? get reserved => values['reserved'] as List<int>?;
  set reserved(List<int>? v) => values['reserved'] = v;
  int? get mtu => values['mtu'] as int?;
  set mtu(int? v) => values['mtu'] = v;
  int? get workers => values['workers'] as int?;
  set workers(int? v) => values['workers'] = v;
  String? get network => values['network'] as String?;
  set network(String? v) => values['network'] = v;

  @override
  String get typeName => 'wireguard';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const ['private_key', 'peer_public_key'];
}

class SingboxOutboundTUICOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundTUICOptions({
    String? server,
    int? server_port,
    String? uuid,
    String? password,
    String? congestion_control,
    String? udp_relay_mode,
    bool? udp_over_stream,
    bool? zero_rtt_handshake,
    String? heartbeat,
    String? network,
    SingboxOutboundTLSOptions? tls,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (uuid != null) values['uuid'] = uuid;
    if (password != null) values['password'] = password;
    if (congestion_control != null)
      values['congestion_control'] = congestion_control;
    if (udp_relay_mode != null) values['udp_relay_mode'] = udp_relay_mode;
    if (udp_over_stream != null) values['udp_over_stream'] = udp_over_stream;
    if (zero_rtt_handshake != null)
      values['zero_rtt_handshake'] = zero_rtt_handshake;
    if (heartbeat != null) values['heartbeat'] = heartbeat;
    if (network != null) values['network'] = network;
    if (tls != null) values['tls'] = tls;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'uuid': 's',
    'password': 's',
    'congestion_control': 's',
    'udp_relay_mode': 's',
    'udp_over_stream': 'b',
    'zero_rtt_handshake': 'b',
    'heartbeat': 's',
    'network': 's',
    'tls': 'tls',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get uuid => values['uuid'] as String?;
  set uuid(String? v) => values['uuid'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  String? get congestion_control => values['congestion_control'] as String?;
  set congestion_control(String? v) => values['congestion_control'] = v;
  String? get udp_relay_mode => values['udp_relay_mode'] as String?;
  set udp_relay_mode(String? v) => values['udp_relay_mode'] = v;
  bool? get udp_over_stream => values['udp_over_stream'] as bool?;
  set udp_over_stream(bool? v) => values['udp_over_stream'] = v;
  bool? get zero_rtt_handshake => values['zero_rtt_handshake'] as bool?;
  set zero_rtt_handshake(bool? v) => values['zero_rtt_handshake'] = v;
  String? get heartbeat => values['heartbeat'] as String?;
  set heartbeat(String? v) => values['heartbeat'] = v;
  String? get network => values['network'] as String?;
  set network(String? v) => values['network'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;

  @override
  String get typeName => 'tuic';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const [
    'server',
    'server_port',
    'uuid',
    'password',
  ];
}

class SingboxOutboundTorOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundTorOptions({
    String? server,
    int? server_port,
    String? executable_path,
    List<String>? extra_args,
    String? data_directory,
    Map<String, dynamic>? torrc,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (executable_path != null) values['executable_path'] = executable_path;
    if (extra_args != null) values['extra_args'] = extra_args;
    if (data_directory != null) values['data_directory'] = data_directory;
    if (torrc != null) values['torrc'] = torrc;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'executable_path': 's',
    'extra_args': 'ls',
    'data_directory': 's',
    'torrc': 'm',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get executable_path => values['executable_path'] as String?;
  set executable_path(String? v) => values['executable_path'] = v;
  List<String>? get extra_args => values['extra_args'] as List<String>?;
  set extra_args(List<String>? v) => values['extra_args'] = v;
  String? get data_directory => values['data_directory'] as String?;
  set data_directory(String? v) => values['data_directory'] = v;
  Map<String, dynamic>? get torrc => values['torrc'] as Map<String, dynamic>?;
  set torrc(Map<String, dynamic>? v) => values['torrc'] = v;

  @override
  String get typeName => 'tor';
  @override
  bool get supportedByOfficialCore => false;
  @override
  List<String> get requiredFields => const [];
}

class SingboxOutboundSSHOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundSSHOptions({
    String? server,
    int? server_port,
    String? user,
    String? password,
    String? private_key,
    String? private_key_path,
    String? private_key_passphrase,
    List<String>? host_key,
    List<String>? host_key_algorithms,
    String? client_version,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (user != null) values['user'] = user;
    if (password != null) values['password'] = password;
    if (private_key != null) values['private_key'] = private_key;
    if (private_key_path != null) values['private_key_path'] = private_key_path;
    if (private_key_passphrase != null)
      values['private_key_passphrase'] = private_key_passphrase;
    if (host_key != null) values['host_key'] = host_key;
    if (host_key_algorithms != null)
      values['host_key_algorithms'] = host_key_algorithms;
    if (client_version != null) values['client_version'] = client_version;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'user': 's',
    'password': 's',
    'private_key': 's',
    'private_key_path': 's',
    'private_key_passphrase': 's',
    'host_key': 'ls',
    'host_key_algorithms': 'ls',
    'client_version': 's',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get user => values['user'] as String?;
  set user(String? v) => values['user'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  String? get private_key => values['private_key'] as String?;
  set private_key(String? v) => values['private_key'] = v;
  String? get private_key_path => values['private_key_path'] as String?;
  set private_key_path(String? v) => values['private_key_path'] = v;
  String? get private_key_passphrase =>
      values['private_key_passphrase'] as String?;
  set private_key_passphrase(String? v) => values['private_key_passphrase'] = v;
  List<String>? get host_key => values['host_key'] as List<String>?;
  set host_key(List<String>? v) => values['host_key'] = v;
  List<String>? get host_key_algorithms =>
      values['host_key_algorithms'] as List<String>?;
  set host_key_algorithms(List<String>? v) => values['host_key_algorithms'] = v;
  String? get client_version => values['client_version'] as String?;
  set client_version(String? v) => values['client_version'] = v;

  @override
  String get typeName => 'ssh';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const ['server', 'server_port', 'user'];
}

class SingboxOutboundAnyTlsOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundAnyTlsOptions({
    String? server,
    int? server_port,
    String? password,
    String? idle_session_check_interval,
    String? idle_session_timeout,
    int? min_idle_session,
    SingboxOutboundTLSOptions? tls,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (password != null) values['password'] = password;
    if (idle_session_check_interval != null)
      values['idle_session_check_interval'] = idle_session_check_interval;
    if (idle_session_timeout != null)
      values['idle_session_timeout'] = idle_session_timeout;
    if (min_idle_session != null) values['min_idle_session'] = min_idle_session;
    if (tls != null) values['tls'] = tls;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'password': 's',
    'idle_session_check_interval': 's',
    'idle_session_timeout': 's',
    'min_idle_session': 'i',
    'tls': 'tls',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  String? get idle_session_check_interval =>
      values['idle_session_check_interval'] as String?;
  set idle_session_check_interval(String? v) =>
      values['idle_session_check_interval'] = v;
  String? get idle_session_timeout => values['idle_session_timeout'] as String?;
  set idle_session_timeout(String? v) => values['idle_session_timeout'] = v;
  int? get min_idle_session => values['min_idle_session'] as int?;
  set min_idle_session(int? v) => values['min_idle_session'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;

  @override
  String get typeName => 'anytls';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const [
    'server',
    'server_port',
    'password',
  ];
}

class SingboxOutboundNaiveOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundNaiveOptions({
    String? server,
    int? server_port,
    String? username,
    String? password,
    bool? quic,
    String? quic_congestion_control,
    Map<String, dynamic>? extra_headers,
    int? insecure_concurrency,
    SingboxOutboundTLSOptions? tls,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (username != null) values['username'] = username;
    if (password != null) values['password'] = password;
    if (quic != null) values['quic'] = quic;
    if (quic_congestion_control != null)
      values['quic_congestion_control'] = quic_congestion_control;
    if (extra_headers != null) values['extra_headers'] = extra_headers;
    if (insecure_concurrency != null)
      values['insecure_concurrency'] = insecure_concurrency;
    if (tls != null) values['tls'] = tls;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'username': 's',
    'password': 's',
    'quic': 'b',
    'quic_congestion_control': 's',
    'extra_headers': 'm',
    'insecure_concurrency': 'i',
    'tls': 'tls',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get username => values['username'] as String?;
  set username(String? v) => values['username'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  bool? get quic => values['quic'] as bool?;
  set quic(bool? v) => values['quic'] = v;
  String? get quic_congestion_control =>
      values['quic_congestion_control'] as String?;
  set quic_congestion_control(String? v) =>
      values['quic_congestion_control'] = v;
  Map<String, dynamic>? get extra_headers =>
      values['extra_headers'] as Map<String, dynamic>?;
  set extra_headers(Map<String, dynamic>? v) => values['extra_headers'] = v;
  int? get insecure_concurrency => values['insecure_concurrency'] as int?;
  set insecure_concurrency(int? v) => values['insecure_concurrency'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;

  @override
  String get typeName => 'naive';
  @override
  bool get supportedByOfficialCore => false;
  @override
  List<String> get requiredFields => const ['server', 'server_port'];
}

class SingboxOutboundSnellOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundSnellOptions({
    String? server,
    int? server_port,
    String? psk,
    int? version,
    Map<String, dynamic>? obfs_opts,
    bool? reuse,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (psk != null) values['psk'] = psk;
    if (version != null) values['version'] = version;
    if (obfs_opts != null) values['obfs_opts'] = obfs_opts;
    if (reuse != null) values['reuse'] = reuse;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'psk': 's',
    'version': 'i',
    'obfs_opts': 'm',
    'reuse': 'b',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get psk => values['psk'] as String?;
  set psk(String? v) => values['psk'] = v;
  int? get version => values['version'] as int?;
  set version(int? v) => values['version'] = v;
  Map<String, dynamic>? get obfs_opts =>
      values['obfs_opts'] as Map<String, dynamic>?;
  set obfs_opts(Map<String, dynamic>? v) => values['obfs_opts'] = v;
  bool? get reuse => values['reuse'] as bool?;
  set reuse(bool? v) => values['reuse'] = v;

  @override
  String get typeName => 'snell';
  @override
  bool get supportedByOfficialCore => false;
  @override
  List<String> get requiredFields => const ['server', 'server_port', 'psk'];
}

class SingboxOutboundTailscaleOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundTailscaleOptions({
    String? server,
    int? server_port,
    String? auth_key,
    String? control_url,
    String? hostname,
    String? state_directory,
    bool? ephemeral,
    bool? accept_routes,
    String? exit_node,
    bool? exit_node_allow_lan_access,
    List<String>? advertise_routes,
    bool? advertise_exit_node,
    bool? system_interface,
    String? system_interface_name,
    int? system_interface_mtu,
    String? udp_timeout,
    int? relay_server_port,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (auth_key != null) values['auth_key'] = auth_key;
    if (control_url != null) values['control_url'] = control_url;
    if (hostname != null) values['hostname'] = hostname;
    if (state_directory != null) values['state_directory'] = state_directory;
    if (ephemeral != null) values['ephemeral'] = ephemeral;
    if (accept_routes != null) values['accept_routes'] = accept_routes;
    if (exit_node != null) values['exit_node'] = exit_node;
    if (exit_node_allow_lan_access != null)
      values['exit_node_allow_lan_access'] = exit_node_allow_lan_access;
    if (advertise_routes != null) values['advertise_routes'] = advertise_routes;
    if (advertise_exit_node != null)
      values['advertise_exit_node'] = advertise_exit_node;
    if (system_interface != null) values['system_interface'] = system_interface;
    if (system_interface_name != null)
      values['system_interface_name'] = system_interface_name;
    if (system_interface_mtu != null)
      values['system_interface_mtu'] = system_interface_mtu;
    if (udp_timeout != null) values['udp_timeout'] = udp_timeout;
    if (relay_server_port != null)
      values['relay_server_port'] = relay_server_port;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'auth_key': 's',
    'control_url': 's',
    'hostname': 's',
    'state_directory': 's',
    'ephemeral': 'b',
    'accept_routes': 'b',
    'exit_node': 's',
    'exit_node_allow_lan_access': 'b',
    'advertise_routes': 'ls',
    'advertise_exit_node': 'b',
    'system_interface': 'b',
    'system_interface_name': 's',
    'system_interface_mtu': 'i',
    'udp_timeout': 's',
    'relay_server_port': 'i',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get auth_key => values['auth_key'] as String?;
  set auth_key(String? v) => values['auth_key'] = v;
  String? get control_url => values['control_url'] as String?;
  set control_url(String? v) => values['control_url'] = v;
  String? get hostname => values['hostname'] as String?;
  set hostname(String? v) => values['hostname'] = v;
  String? get state_directory => values['state_directory'] as String?;
  set state_directory(String? v) => values['state_directory'] = v;
  bool? get ephemeral => values['ephemeral'] as bool?;
  set ephemeral(bool? v) => values['ephemeral'] = v;
  bool? get accept_routes => values['accept_routes'] as bool?;
  set accept_routes(bool? v) => values['accept_routes'] = v;
  String? get exit_node => values['exit_node'] as String?;
  set exit_node(String? v) => values['exit_node'] = v;
  bool? get exit_node_allow_lan_access =>
      values['exit_node_allow_lan_access'] as bool?;
  set exit_node_allow_lan_access(bool? v) =>
      values['exit_node_allow_lan_access'] = v;
  List<String>? get advertise_routes =>
      values['advertise_routes'] as List<String>?;
  set advertise_routes(List<String>? v) => values['advertise_routes'] = v;
  bool? get advertise_exit_node => values['advertise_exit_node'] as bool?;
  set advertise_exit_node(bool? v) => values['advertise_exit_node'] = v;
  bool? get system_interface => values['system_interface'] as bool?;
  set system_interface(bool? v) => values['system_interface'] = v;
  String? get system_interface_name =>
      values['system_interface_name'] as String?;
  set system_interface_name(String? v) => values['system_interface_name'] = v;
  int? get system_interface_mtu => values['system_interface_mtu'] as int?;
  set system_interface_mtu(int? v) => values['system_interface_mtu'] = v;
  String? get udp_timeout => values['udp_timeout'] as String?;
  set udp_timeout(String? v) => values['udp_timeout'] = v;
  int? get relay_server_port => values['relay_server_port'] as int?;
  set relay_server_port(int? v) => values['relay_server_port'] = v;

  @override
  String get typeName => 'tailscale';
  @override
  bool get supportedByOfficialCore => true;
  @override
  List<String> get requiredFields => const [];
}

class SingboxOutboundOpenvpnOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundOpenvpnOptions({
    String? server,
    int? server_port,
    String? username,
    String? password,
    String? config,
    String? config_path,
    SingboxOutboundTLSOptions? tls,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (username != null) values['username'] = username;
    if (password != null) values['password'] = password;
    if (config != null) values['config'] = config;
    if (config_path != null) values['config_path'] = config_path;
    if (tls != null) values['tls'] = tls;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'username': 's',
    'password': 's',
    'config': 's',
    'config_path': 's',
    'tls': 'tls',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get username => values['username'] as String?;
  set username(String? v) => values['username'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  String? get config => values['config'] as String?;
  set config(String? v) => values['config'] = v;
  String? get config_path => values['config_path'] as String?;
  set config_path(String? v) => values['config_path'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;

  @override
  String get typeName => 'openvpn-client';
  @override
  bool get supportedByOfficialCore => false;
  @override
  List<String> get requiredFields => const ['server', 'server_port'];
}

class SingboxOutboundMieruOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundMieruOptions({
    String? server,
    int? server_port,
    String? username,
    String? password,
    String? transport,
    String? multiplexing,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (username != null) values['username'] = username;
    if (password != null) values['password'] = password;
    if (transport != null) values['transport'] = transport;
    if (multiplexing != null) values['multiplexing'] = multiplexing;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'username': 's',
    'password': 's',
    'transport': 's',
    'multiplexing': 's',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get username => values['username'] as String?;
  set username(String? v) => values['username'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  String? get transport => values['transport'] as String?;
  set transport(String? v) => values['transport'] = v;
  String? get multiplexing => values['multiplexing'] as String?;
  set multiplexing(String? v) => values['multiplexing'] = v;

  @override
  String get typeName => 'mieru';
  @override
  bool get supportedByOfficialCore => false;
  @override
  List<String> get requiredFields => const ['server', 'server_port'];
}

class SingboxOutboundSudokuOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundSudokuOptions({
    String? server,
    int? server_port,
    String? key,
    String? aead_method,
    int? padding_min,
    int? padding_max,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (key != null) values['key'] = key;
    if (aead_method != null) values['aead_method'] = aead_method;
    if (padding_min != null) values['padding_min'] = padding_min;
    if (padding_max != null) values['padding_max'] = padding_max;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'key': 's',
    'aead_method': 's',
    'padding_min': 'i',
    'padding_max': 'i',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get key => values['key'] as String?;
  set key(String? v) => values['key'] = v;
  String? get aead_method => values['aead_method'] as String?;
  set aead_method(String? v) => values['aead_method'] = v;
  int? get padding_min => values['padding_min'] as int?;
  set padding_min(int? v) => values['padding_min'] = v;
  int? get padding_max => values['padding_max'] as int?;
  set padding_max(int? v) => values['padding_max'] = v;

  @override
  String get typeName => 'sudoku';
  @override
  bool get supportedByOfficialCore => false;
  @override
  List<String> get requiredFields => const ['server', 'server_port'];
}

class SingboxOutboundTrustTunnelOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundTrustTunnelOptions({
    String? server,
    int? server_port,
    String? username,
    String? password,
    SingboxOutboundTLSOptions? tls,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (username != null) values['username'] = username;
    if (password != null) values['password'] = password;
    if (tls != null) values['tls'] = tls;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'username': 's',
    'password': 's',
    'tls': 'tls',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get username => values['username'] as String?;
  set username(String? v) => values['username'] = v;
  String? get password => values['password'] as String?;
  set password(String? v) => values['password'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;

  @override
  String get typeName => 'trusttunnel';
  @override
  bool get supportedByOfficialCore => false;
  @override
  List<String> get requiredFields => const ['server', 'server_port'];
}

class SingboxOutboundMasqueOptions extends SingboxOutboundOptionsBase {
  SingboxOutboundMasqueOptions({
    String? server,
    int? server_port,
    String? private_key,
    String? public_key,
    String? ip,
    String? ipv6,
    int? mtu,
    SingboxOutboundTLSOptions? tls,
  }) {
    if (server != null) values['server'] = server;
    if (server_port != null) values['server_port'] = server_port;
    if (private_key != null) values['private_key'] = private_key;
    if (public_key != null) values['public_key'] = public_key;
    if (ip != null) values['ip'] = ip;
    if (ipv6 != null) values['ipv6'] = ipv6;
    if (mtu != null) values['mtu'] = mtu;
    if (tls != null) values['tls'] = tls;
  }
  @override
  Map<String, String> get fieldKinds => const {
    'server': 's',
    'server_port': 'i',
    'private_key': 's',
    'public_key': 's',
    'ip': 's',
    'ipv6': 's',
    'mtu': 'i',
    'tls': 'tls',
  };
  String? get server => values['server'] as String?;
  set server(String? v) => values['server'] = v;
  int? get server_port => values['server_port'] as int?;
  set server_port(int? v) => values['server_port'] = v;
  String? get private_key => values['private_key'] as String?;
  set private_key(String? v) => values['private_key'] = v;
  String? get public_key => values['public_key'] as String?;
  set public_key(String? v) => values['public_key'] = v;
  String? get ip => values['ip'] as String?;
  set ip(String? v) => values['ip'] = v;
  String? get ipv6 => values['ipv6'] as String?;
  set ipv6(String? v) => values['ipv6'] = v;
  int? get mtu => values['mtu'] as int?;
  set mtu(int? v) => values['mtu'] = v;
  SingboxOutboundTLSOptions? get tls =>
      values['tls'] as SingboxOutboundTLSOptions?;
  set tls(SingboxOutboundTLSOptions? v) => values['tls'] = v;

  @override
  String get typeName => 'masque';
  @override
  bool get supportedByOfficialCore => false;
  @override
  List<String> get requiredFields => const ['server', 'server_port'];
}

/// Aggregate outbound model used by the profile edit UI: one nullable
/// field per protocol, [type]/[tag]/[server]/[server_port] mirrored at
/// the top level, dialer fields flattened into the outbound JSON the
/// way the official core expects them.
class SingboxOutboundOptions {
  String type = '';
  String tag = '';
  String server = '';
  int server_port = 0;
  SingboxOutboundDialerOptions? dialer;

  SingboxOutboundShadowsocksOptions? shadowsocks;
  SingboxOutboundShadowsocksROptions? shadowsocksr;
  SingboxOutboundShadowTLSOptions? shadowtls;
  SingboxOutboundVMessOptions? vmess;
  SingboxOutboundVLESSOptions? vless;
  SingboxOutboundTrojanOptions? trojan;
  SingboxOutboundSocksOptions? socks;
  SingboxOutboundHTTPOptions? http;
  SingboxOutboundHysteriaOptions? hysteria;
  SingboxOutboundHysteria2Options? hysteria2;
  SingboxOutboundWireGuardOptions? wg;
  SingboxOutboundTUICOptions? tuic;
  SingboxOutboundTorOptions? tor;
  SingboxOutboundSSHOptions? ssh;
  SingboxOutboundAnyTlsOptions? anytls;
  SingboxOutboundNaiveOptions? naive;
  SingboxOutboundSnellOptions? snell;
  SingboxOutboundTailscaleOptions? tailscale;
  SingboxOutboundOpenvpnOptions? openvpn;
  SingboxOutboundMieruOptions? mieru;
  SingboxOutboundSudokuOptions? sudoku;
  SingboxOutboundTrustTunnelOptions? trusttunnel;
  SingboxOutboundMasqueOptions? masque;

  /// Verbatim copy for unknown types so editing/saving cannot drop it.
  Map<String, dynamic> _rawFallback = {};

  SingboxOutboundOptionsBase? get protocol {
    switch (type) {
      case 'shadowsocks':
        return shadowsocks;
      case 'shadowsocksr':
        return shadowsocksr;
      case 'shadowtls':
        return shadowtls;
      case 'vmess':
        return vmess;
      case 'vless':
        return vless;
      case 'trojan':
        return trojan;
      case 'socks':
        return socks;
      case 'http':
        return http;
      case 'hysteria':
        return hysteria;
      case 'hysteria2':
        return hysteria2;
      case 'wireguard':
        return wg;
      case 'tuic':
        return tuic;
      case 'tor':
        return tor;
      case 'ssh':
        return ssh;
      case 'anytls':
        return anytls;
      case 'naive':
        return naive;
      case 'snell':
        return snell;
      case 'tailscale':
        return tailscale;
      case 'openvpn-client':
        return openvpn;
      case 'mieru':
        return mieru;
      case 'sudoku':
        return sudoku;
      case 'trusttunnel':
        return trusttunnel;
      case 'masque':
        return masque;
    }
    return null;
  }

  set protocol(SingboxOutboundOptionsBase? v) {
    shadowsocks = v is SingboxOutboundShadowsocksOptions ? v : shadowsocks;
    shadowsocksr = v is SingboxOutboundShadowsocksROptions ? v : shadowsocksr;
    shadowtls = v is SingboxOutboundShadowTLSOptions ? v : shadowtls;
    vmess = v is SingboxOutboundVMessOptions ? v : vmess;
    vless = v is SingboxOutboundVLESSOptions ? v : vless;
    trojan = v is SingboxOutboundTrojanOptions ? v : trojan;
    socks = v is SingboxOutboundSocksOptions ? v : socks;
    http = v is SingboxOutboundHTTPOptions ? v : http;
    hysteria = v is SingboxOutboundHysteriaOptions ? v : hysteria;
    hysteria2 = v is SingboxOutboundHysteria2Options ? v : hysteria2;
    wg = v is SingboxOutboundWireGuardOptions ? v : wg;
    tuic = v is SingboxOutboundTUICOptions ? v : tuic;
    tor = v is SingboxOutboundTorOptions ? v : tor;
    ssh = v is SingboxOutboundSSHOptions ? v : ssh;
    anytls = v is SingboxOutboundAnyTlsOptions ? v : anytls;
    naive = v is SingboxOutboundNaiveOptions ? v : naive;
    snell = v is SingboxOutboundSnellOptions ? v : snell;
    tailscale = v is SingboxOutboundTailscaleOptions ? v : tailscale;
    openvpn = v is SingboxOutboundOpenvpnOptions ? v : openvpn;
    mieru = v is SingboxOutboundMieruOptions ? v : mieru;
    sudoku = v is SingboxOutboundSudokuOptions ? v : sudoku;
    trusttunnel = v is SingboxOutboundTrustTunnelOptions ? v : trusttunnel;
    masque = v is SingboxOutboundMasqueOptions ? v : masque;
  }

  static SingboxOutboundOptionsBase? newProtocol(String type) {
    switch (type) {
      case 'shadowsocks':
        return SingboxOutboundShadowsocksOptions();
      case 'shadowsocksr':
        return SingboxOutboundShadowsocksROptions();
      case 'shadowtls':
        return SingboxOutboundShadowTLSOptions();
      case 'vmess':
        return SingboxOutboundVMessOptions();
      case 'vless':
        return SingboxOutboundVLESSOptions();
      case 'trojan':
        return SingboxOutboundTrojanOptions();
      case 'socks':
        return SingboxOutboundSocksOptions();
      case 'http':
        return SingboxOutboundHTTPOptions();
      case 'hysteria':
        return SingboxOutboundHysteriaOptions();
      case 'hysteria2':
        return SingboxOutboundHysteria2Options();
      case 'wireguard':
        return SingboxOutboundWireGuardOptions();
      case 'tuic':
        return SingboxOutboundTUICOptions();
      case 'tor':
        return SingboxOutboundTorOptions();
      case 'ssh':
        return SingboxOutboundSSHOptions();
      case 'anytls':
        return SingboxOutboundAnyTlsOptions();
      case 'naive':
        return SingboxOutboundNaiveOptions();
      case 'snell':
        return SingboxOutboundSnellOptions();
      case 'tailscale':
        return SingboxOutboundTailscaleOptions();
      case 'openvpn-client':
        return SingboxOutboundOpenvpnOptions();
      case 'mieru':
        return SingboxOutboundMieruOptions();
      case 'sudoku':
        return SingboxOutboundSudokuOptions();
      case 'trusttunnel':
        return SingboxOutboundTrustTunnelOptions();
      case 'masque':
        return SingboxOutboundMasqueOptions();
    }
    return null;
  }

  bool get supportedByOfficialCore => SingboxOutboundType.isSupportedName(type);

  String? get unsupportedReason => supportedByOfficialCore
      ? null
      : SingboxOutboundType.unsupportedMessage(type);

  /// Structural validity (known type with a protocol model). Unsupported
  /// protocols are still "valid" models so they can be displayed; use
  /// [unsupportedReason]/protocol.getRequired() before connecting.
  bool isValid() =>
      type.isNotEmpty &&
      SingboxOutboundType.fromName(type) != null &&
      protocol != null;

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) return;
    type = map['type']?.toString() ?? '';
    tag = map['tag']?.toString() ?? '';
    _rawFallback = Map<String, dynamic>.from(map);
    final p = newProtocol(type);
    protocol = p;
    if (p != null) {
      p.fromJson(map);
      server = p.server ?? '';
      server_port = p.server_port ?? 0;
    } else {
      server = map['server']?.toString() ?? '';
      server_port = (map['server_port'] as num?)?.toInt() ?? 0;
    }
    dialer = SingboxOutboundDialerOptions();
    dialer!.fromJson(map);
    if (dialer!.values.values.every(_isEmptyValue)) {
      // Keep a dialer object: the edit UI writes dialer?.detour.
      dialer = SingboxOutboundDialerOptions();
    }
  }

  Map<String, dynamic> toJson() {
    final p = protocol;
    if (p == null) {
      final out = Map<String, dynamic>.from(_rawFallback);
      if (type.isNotEmpty) out['type'] = type;
      if (tag.isNotEmpty) out['tag'] = tag;
      return out;
    }
    if (server.isNotEmpty) p.server = server;
    if (server_port != 0) p.server_port = server_port;
    final out = <String, dynamic>{'type': type, 'tag': tag};
    out.addAll(p.toJson());
    if (dialer != null) out.addAll(dialer!.toJson());
    return out;
  }

  Future<List<GroupItem>> getWidgetOptions(
    BuildContext context,
    SetStateCallback? setstate,
  ) async {
    final p = protocol;
    if (p == null) return [];
    return editorOptions(
      template: p.editorTemplate(),
      current: p.toJson(),
      onChanged: (map) {
        p.fromJson(map);
        server = p.server ?? '';
        server_port = p.server_port ?? 0;
      },
    );
  }

  /// Generic field editor: one row per scalar leaf of [template],
  /// values taken from [current]; edits are parsed back by leaf type
  /// and handed to [onChanged] as a full map.
  static List<GroupItem> editorOptions({
    required Map<String, dynamic> template,
    required Map<String, dynamic> current,
    required void Function(Map<String, dynamic>) onChanged,
  }) {
    final working = _deepMerge(template, current);
    final options = <GroupItemOptions>[];

    void emit(List<String> path, dynamic templateValue) {
      final name = path.join('.');
      dynamic value = working;
      for (final key in path) {
        value = (value as Map)[key];
      }
      void setValue(dynamic v) {
        Map node = working;
        for (var i = 0; i < path.length - 1; i++) {
          node = node[path[i]] as Map;
        }
        node[path.last] = v;
        onChanged(_deepCopy(working));
      }

      if (templateValue is bool) {
        options.add(
          GroupItemOptions(
            switchOptions: GroupItemSwitchOptions(
              name: name,
              switchValue: value == true,
              onSwitch: (bool v) async => setValue(v),
            ),
          ),
        );
      } else if (templateValue is List) {
        options.add(
          GroupItemOptions(
            textFormFieldOptions: GroupItemTextFieldOptions(
              name: name,
              text: (value as List? ?? []).join(','),
              textWidthPercent: 0.6,
              onChanged: (String text) {
                final parts = text
                    .split(',')
                    .map((e) => e.trim())
                    .where((e) => e.isNotEmpty)
                    .toList();
                // Numeric lists (reserved, port-like) stay numeric.
                final numeric = parts.every((e) => int.tryParse(e) != null);
                setValue(
                  numeric && parts.isNotEmpty
                      ? parts.map(int.parse).toList()
                      : parts,
                );
              },
            ),
          ),
        );
      } else if (templateValue is Map) {
        options.add(
          GroupItemOptions(
            textFormFieldOptions: GroupItemTextFieldOptions(
              name: name,
              text: (value as Map? ?? {}).entries
                  .map((e) => '${e.key}:${e.value}')
                  .join(','),
              textWidthPercent: 0.6,
              onChanged: (String text) {
                final map = <String, dynamic>{};
                for (final part in text.split(',')) {
                  final i = part.indexOf(':');
                  if (i > 0) {
                    map[part.substring(0, i).trim()] = part
                        .substring(i + 1)
                        .trim();
                  }
                }
                setValue(map);
              },
            ),
          ),
        );
      } else {
        options.add(
          GroupItemOptions(
            textFormFieldOptions: GroupItemTextFieldOptions(
              name: name,
              text: value?.toString() ?? '',
              textWidthPercent: 0.6,
              onChanged: (String text) {
                if (templateValue is int) {
                  setValue(int.tryParse(text.trim()) ?? 0);
                } else {
                  setValue(text.trim());
                }
              },
            ),
          ),
        );
      }
    }

    void walk(List<String> path, Map<String, dynamic> node) {
      node.forEach((key, value) {
        if (value is Map<String, dynamic> &&
            value.isNotEmpty &&
            value.values.any((v) => v is Map || v is bool || v is int)) {
          // Nested options block (tls/transport/...): expand leaves,
          // except free-form maps (headers/torrc) handled as one row.
          final isFreeForm = value.isEmpty;
          if (!isFreeForm) {
            walk([...path, key], value);
            return;
          }
        }
        emit([...path, key], value);
      });
    }

    walk([], template);
    return [GroupItem(options: options)];
  }

  static Map<String, dynamic> _deepCopy(Map<String, dynamic> map) {
    return map.map((k, v) {
      if (v is Map<String, dynamic>) return MapEntry(k, _deepCopy(v));
      if (v is Map) {
        return MapEntry(
          k,
          _deepCopy(v.map((a, b) => MapEntry(a.toString(), b))),
        );
      }
      if (v is List) return MapEntry(k, List<dynamic>.from(v));
      return MapEntry(k, v);
    });
  }

  static Map<String, dynamic> _deepMerge(
    Map<String, dynamic> template,
    Map<String, dynamic> current,
  ) {
    final out = _deepCopy(template);
    current.forEach((key, value) {
      final existing = out[key];
      if (existing is Map<String, dynamic> && value is Map) {
        out[key] = _deepMerge(
          existing,
          value.map((a, b) => MapEntry(a.toString(), b)),
        );
      } else {
        out[key] = value is Map
            ? _deepCopy(value.map((a, b) => MapEntry(a.toString(), b)))
            : value;
      }
    });
    return out;
  }
}
