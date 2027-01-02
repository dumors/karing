// sing-box config generation for the OFFICIAL sing-box core.
//
// Design notes (see ~/workspace/karing-fork/PLAN.md §3.2/§6.3):
// * Pure Dart: this file must not import SettingManager/ServerManager
//   (they import this file; a cycle would also make unit tests need the
//   whole app). Runtime settings are injected through
//   [SingboxConfigBuilder.settings] by VPNService.setServer before
//   building; defaults below mirror SettingManager defaults so the
//   profile-share export path still produces a sane config.
// * Protocols the official core does not have (shadowsocksr, snell,
//   mieru, sudoku, trusttunnel, masque, openvpn, ...) fail loudly with
//   [UnsupportedError] instead of being silently dropped or faked.
// * route.final never defaults to direct: pretending to be proxied while
//   going direct is exactly the "connected but sites don't open / leak"
//   failure this fork exists to fix.
// * urltest probes a real site, not only generate_204: a node that can
//   reach gstatic but not real sites must not look "available".
import 'dart:convert';

import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/exit_pool.dart';
import 'package:karing/app/utils/service_groups.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/singbox_dns.dart';
import 'package:tuple/tuple.dart';

export 'package:karing/app/utils/singbox_outbound.dart';

const String kDnsTagResolver = 'dns_resolver';
const String kDnsTagOutbound = 'dns_outbound';
const String kDnsTagDirect = 'dns_direct';
const String kDnsTagProxy = 'dns_proxy';
const String kDnsTagBlock = 'dns_block';

class SingboxInboundMixedOptions {
  String type = 'mixed';
  String tag = 'mixed_in';
  String listen = '127.0.0.1';
  int listen_port = 0;
  Map<String, dynamic> toJson() => {
    'type': type,
    'tag': tag,
    'listen': listen,
    'listen_port': listen_port,
  };
}

const String kOutboundTagUrltest = 'urltest';

/// Selector wrapping route.final so candidate switching (validation,
/// auto-apply, degraded switch) goes through clash_api
/// PUT /proxies/easylink-select instead of regenerating the config
/// and restarting the core per candidate.
const String kOutboundTagSelector = 'easylink-select';
const String kOutboundTagDirect = 'direct';
const String kOutboundTagBlock = 'block';

const String kOutboundTypeUrltest = 'urltest';
const String kOutboundTypeSelector = 'selector';
const String kOutboundTypeDirect = 'direct';
const String kOutboundTypeBlock = 'block';
const String kOutboundTypeDns = 'dns';

/// Real-site probe target for urltest / delay checks. Deliberately NOT a
/// generate_204 connectivity endpoint.
const String kRealSiteUrlTestUrl = 'https://www.youtube.com/';

enum SingboxExportType { karing, tvos }

class SingboxInboundTunOptions {
  static const String tag = 'tun_in';
  static String ipv4Address = '172.19.0.1';
  static String ipv6Address = 'fdfe:dcba:9876::1';

  String type = 'tun';
  List<String> address = [];
  int mtu = 4064;
  bool autoRoute = true;
  bool strictRoute = false;
  String stack = 'gvisor';
  List<String> includePackage = [];
  List<String> excludePackage = [];
  // Snake-case aliases: existing call sites assign these names.
  List<String> get include_package => includePackage;
  set include_package(List<String> v) => includePackage = v;
  List<String> get exclude_package => excludePackage;
  set exclude_package(List<String> v) => excludePackage = v;

  Map<String, dynamic> toJson() => {
    'type': type,
    'tag': tag,
    'address': address.isEmpty
        ? ['$ipv4Address/30', '$ipv6Address/126']
        : address,
    'mtu': mtu,
    'auto_route': autoRoute,
    'strict_route': strictRoute,
    'stack': stack,
    if (includePackage.isNotEmpty) 'include_package': includePackage,
    if (excludePackage.isNotEmpty) 'exclude_package': excludePackage,
  };
}

class SingboxDNS {
  List<dynamic> servers = [];
  List<dynamic> rules = [];
  String finalServer = '';
  String strategy = 'ipv4_only';
  bool independentCache = true;

  Map<String, dynamic> toJson() => {
    'servers': servers,
    if (rules.isNotEmpty) 'rules': rules,
    if (finalServer.isNotEmpty) 'final': finalServer,
    'strategy': strategy,
    'independent_cache': independentCache,
  };
}

class SingboxRoute {
  List<dynamic> rules = [];
  List<dynamic> ruleSet = [];
  String finalOutbound = kOutboundTagUrltest;
  bool autoDetectInterface = true;
  String defaultDomainResolver = '';
  // Non-serialized diagnostics (e.g. rule-sets skipped for lack of a
  // local .srs directory). Callers should surface these, not hide them.
  List<String> warnings = [];

  Map<String, dynamic> toJson() => {
    'rules': rules,
    if (ruleSet.isNotEmpty) 'rule_set': ruleSet,
    'final': finalOutbound,
    'auto_detect_interface': autoDetectInterface,
    if (defaultDomainResolver.isNotEmpty)
      'default_domain_resolver': defaultDomainResolver,
  };
}

/// Whole-config model; JsonEncoder serializes it via [toJson].
class SingboxConfig {
  Map<String, dynamic> log = {'level': 'info', 'timestamp': true};
  SingboxDNS? dns;
  List<dynamic> inbounds = [];
  List<dynamic> outbounds = [];
  List<dynamic> endpoints = [];
  SingboxRoute? route;
  dynamic ntp;
  Map<String, dynamic> experimental = {};

  Map<String, dynamic> toJson() => {
    'log': log,
    if (dns != null) 'dns': dns!.toJson(),
    'inbounds': inbounds,
    'outbounds': outbounds,
    if (endpoints.isNotEmpty) 'endpoints': endpoints,
    if (route != null) 'route': route!.toJson(),
    if (ntp != null) 'ntp': ntp,
    if (experimental.isNotEmpty) 'experimental': experimental,
  };
}

/// Settings injected by VPNService (from SettingManager) before building.
/// Defaults mirror SettingManager defaults.
class SingboxBuilderSettings {
  String host = '127.0.0.1';
  int mixedRulePort = 3067;
  int mixedDirectPort = 3065;
  int mixedForwardPort = 3066;
  int controlPort = 3057;
  String clashSecret = '';
  String logLevel = 'info';

  bool tunEnable = true;
  List<String> tunAddress = [];
  int tunMtu = 4064;
  String tunStack = 'gvisor';
  bool tunAutoRoute = true;
  bool tunStrictRoute = false;
  List<String> tunIncludePackage = [];
  List<String> tunExcludePackage = [];

  String ipStrategy = 'ipv4_only';
  String regionCode = '';
  List<String> resolverDns = ['local', 'https://1.1.1.1/dns-query'];
  List<String> directDns = ['local', 'udp://8.8.8.8'];
  List<String> proxyDns = [
    'https://1.1.1.1/dns-query',
    'https://8.8.8.8/dns-query',
  ];
  // fakeip / proxy / direct
  String dnsProxyResolveMode = 'fakeip';

  String urlTestUrl = 'https://www.gstatic.com/generate_204';
  String urlTestInterval = '10m';
  int urlTestTolerance = 50;
  String urlTestIdleTimeout = '';

  /// Candidate subset for the main urltest group (<=40). Empty =
  /// all nodes (legacy/export path). The app layer is the selection
  /// brain; the core group is a fallback that must be able to
  /// finish a probe round.
  List<String> urltestMembers = [];

  /// Planned service groups (selectors + rules). Null = none.
  ServicePlan? servicePlan;

  bool proxyAll = false;
  bool privateDirect = true;
  // Outbound tag route.final points at. Set by VPNService to the user's
  // current selection (node tag / urltest / direct only if the user
  // explicitly selected direct).
  String finalOutboundTag = kOutboundTagUrltest;
  // Custom urltest groups: remark -> member outbound tags.
  Map<String, List<String>> customUrltests = {};
  // Local rule-set (.srs) directories; empty = cannot define rule-sets.
  // These must be runtime-readable directories the core can open
  // (VPNService copies bundled assets there via RuleSetFiles); the
  // file for geosite:cn is <geositeDir>/cn.srs.
  String geositeDir = '';
  String geoipDir = '';
  String aclDir = '';
  // Existence check for local rule-set files, injected by VPNService.
  // When set and a file is missing, the rule-set is skipped with a
  // warning instead of emitting a path the core crashes on. Null =
  // cannot verify (profile export), definitions are emitted as-is.
  bool Function(String path)? ruleSetFileExists;
  // Rule-set definitions carried by subscriptions
  // (ServerDiversionGroupRuleSetItem JSON maps). A diversion rule
  // referencing one by tag gets its definition emitted; unreferenced
  // definitions are not emitted (no needless remote downloads).
  List<Map<String, dynamic>> extraRuleSets = [];

  bool ntpEnable = false;
  String ntpServer = 'time.windows.com';
  int ntpPort = 123;
}

class SingboxConfigBuilder {
  static SingboxBuilderSettings settings = SingboxBuilderSettings();

  /// Outbound types the official sing-box core implements. wireguard and
  /// tailscale are endpoints in official sing-box (see [endpoints]).
  static const Set<String> officialOutboundTypes = {
    'direct',
    'block',
    'socks',
    'http',
    'shadowsocks',
    'vmess',
    'trojan',
    'vless',
    'shadowtls',
    'hysteria',
    'hysteria2',
    'tuic',
    'ssh',
    'anytls',
    'selector',
    'urltest',
    'wireguard',
    'tailscale',
    'openvpn-client',
  };

  static const Set<String> _internalRawKeys = {
    'groupid',
    'index',
    'latency',
    'latency_history_ms',
    'latency_updated_at',
    'attach',
    'outlet_ip',
    'outlet_region',
    'remark',
  };

  /// Single node -> official outbound JSON (Map), or null when the node
  /// carries no usable server info. Throws [UnsupportedError] for
  /// protocol types the official core does not implement.
  static dynamic buildOutbound(ProxyConfig server) {
    final type = server.type.trim().toLowerCase();
    if (type == kOutboundTypeUrltest || type == kOutboundTypeSelector) {
      // Placeholder for the auto-select group; outbounds() expands it.
      return {
        'type': 'urltest',
        'tag': server.tag.isEmpty ? kOutboundTagUrltest : server.tag,
        'outbounds': <String>[],
        'url': settings.urlTestUrl,
        'interval': settings.urlTestInterval,
        'tolerance': settings.urlTestTolerance,
        if (settings.urlTestIdleTimeout.isNotEmpty)
          'idle_timeout': settings.urlTestIdleTimeout,
      };
    }
    if (type == kOutboundTypeDirect) {
      return {'type': 'direct', 'tag': kOutboundTagDirect};
    }
    if (type == kOutboundTypeBlock) {
      return {'type': 'block', 'tag': kOutboundTagBlock};
    }
    if (!officialOutboundTypes.contains(type)) {
      throw UnsupportedError(
        '节点 "${server.tag}" 的协议 "$type" 官方 sing-box 核心不支持'
        '（魔改核心私有协议），已明确报错而不是假装可用。'
        '请换用 vless/vmess/trojan/shadowsocks/hysteria2/tuic 等官方协议节点。',
      );
    }
    final raw = server.raw;
    if (type == 'wireguard') {
      // Official core wants an endpoint shape (address + peers[]);
      // subscription shapes (Clash/flat) are converted, preserving
      // AllowedIPs and persistent keepalive.
      final endpoint = normalizeWireguardEndpoint(
        raw.isNotEmpty
            ? raw
            : {'server': server.server, 'server_port': server.serverport},
        tag: server.tag,
      );
      if (endpoint == null) {
        throw UnsupportedError(
          '节点 "${server.tag}" 的 WireGuard 配置不完整（缺私钥/地址/peer 公钥），已明确报错',
        );
      }
      return endpoint;
    }
    if (type == 'openvpn-client' || type == 'openvpn') {
      // Official 1.14 openvpn-client endpoint. Only the endpoint
      // shape (servers + tls) is accepted; anything else fails
      // loudly instead of being silently dropped.
      if (raw['servers'] is List && raw['tls'] is Map) {
        return {...raw, 'type': 'openvpn-client', 'tag': server.tag};
      }
      throw UnsupportedError(
        '节点 "${server.tag}" 的 OpenVPN 配置不是官方 openvpn-client 形状，请通过服务分流页的 Proton/家宽入口导入 .ovpn',
      );
    }
    final Map<String, dynamic> outbound;
    if (raw.isNotEmpty) {
      outbound = {};
      raw.forEach((k, v) {
        final key = k.toString();
        if (_internalRawKeys.contains(key)) return;
        if (v == null) return;
        // Deep copy nested maps/lists: normalization below must not
        // mutate the persisted raw in place.
        outbound[key] = (v is Map || v is List) ? jsonDecode(jsonEncode(v)) : v;
      });
    } else {
      outbound = {};
    }
    // Re-normalize at generation time: subscriptions imported by an
    // older build keep their old parsed raw across upgrades, so
    // parser-only fixes (SNI<->WS Host fill, ALPN h2 removal, ws
    // ?ed= extraction) never reach those nodes. Generation is the
    // one path every stored node passes through.
    ProxyConfUtils.normalizeTransportTls(outbound);
    // A subscription-supplied domain_resolver can point at a tag
    // that does not exist here (or at fakeip), silently breaking
    // every node dial; node hostnames always resolve through
    // route.default_domain_resolver (dns-resolver).
    outbound.remove('domain_resolver');
    outbound['type'] = type;
    outbound['tag'] = server.tag;
    // A dialer detour to the empty built-in direct outbound is the
    // default routing; omit it (same start-time rejection class as
    // DNS detours, see singbox_dns.dart).
    final rawDetour = outbound['detour']?.toString() ?? '';
    if (rawDetour.isEmpty || rawDetour == kOutboundTagDirect) {
      outbound.remove('detour');
    }
    if (server.server.isNotEmpty) {
      outbound['server'] = server.server;
    }
    if (server.serverport > 0) {
      outbound['server_port'] = server.serverport;
    }
    final needsServer = !{
      'wireguard',
      'tailscale',
      'tor',
      'openvpn-client',
    }.contains(type);
    if (needsServer &&
        (outbound['server'] == null || outbound['server'].toString().isEmpty)) {
      return null;
    }
    return outbound;
  }

  static dynamic ntp() {
    if (!settings.ntpEnable) return null;
    // No detour: NTP goes direct by default, and a detour to the
    // empty built-in direct outbound is rejected at core start.
    return {
      'enabled': true,
      'server': settings.ntpServer,
      'server_port': settings.ntpPort,
      'interval': '30m',
    };
  }

  /// Deep equality for config maps (key order independent enough for
  /// our generated maps: same construction path, same order).
  static bool _sameConfig(dynamic a, dynamic b) =>
      jsonEncode(a) == jsonEncode(b);

  /// First free tag derived from [base] given [taken]: base, base-2, ...
  static String _freeTag(String base, Set<String> taken) {
    if (!taken.contains(base)) return base;
    var suffix = 2;
    while (taken.contains('$base-$suffix')) {
      suffix++;
    }
    return '$base-$suffix';
  }

  /// DNS section. [proxyDetourTag] is the outbound proxy-DNS traffic is
  /// sent through (defaults to route final); [proxyDnsUrls] overrides the
  /// configured proxy DNS list when given.
  static ReturnResult<SingboxDNS> dns(
    bool tunMode,
    SingboxExportType type,
    String? proxyDetourTag,
    List<String>? proxyDnsUrls,
  ) {
    final detour = (proxyDetourTag == null || proxyDetourTag.isEmpty)
        ? settings.finalOutboundTag
        : proxyDetourTag;
    final resolverTag = 'dns-resolver';
    final resolver = SingboxDNSDomainResolver(
      server: resolverTag,
      strategy: settings.ipStrategy,
    );

    List<dynamic> parseGroup(
      List<String> urls,
      String groupTag,
      String? groupDetour, {
      bool preferUdpPrimary = false,
    }) {
      // The group tag (dns.final / rules refer to it) must land on a
      // server that can actually resolve on its own: official
      // sing-box has NO in-group fallback, extra servers in the list
      // are never tried. The default resolver/direct lists start
      // with `local`, which on Android depends on the platform
      // LocalDNSTransport alone — if that path fails or returns
      // polluted answers, every node hostname dial fails with it
      // (326 nodes, 2 alive). Promote the first non-local server to
      // primary; `local` stays defined as an extra.
      // Prefer plain UDP (223.6.6.6 / 8.8.8.8 class) as primary: it
      // needs no TLS handshake and no domain resolution of its own,
      // unlike DoH to 1.1.1.1 which is reset on some CN networks.
      int schemeRank(String u) {
        final s = u.trim().toLowerCase();
        if (s.startsWith('udp://')) return 0;
        if (s.startsWith('tcp://')) return 1;
        if (s.startsWith('https://')) return 2;
        if (s.startsWith('tls://')) return 3;
        if (s == 'local') return 5;
        return 4;
      }

      // Only the resolver group (node hostname dials) gets the
      // reordered primary; direct/proxy groups keep list order so
      // local-name resolution via `local` is not broken.
      final ordered = preferUdpPrimary
          ? (urls.asMap().entries.toList()..sort((a, b) {
                  final r = schemeRank(a.value).compareTo(schemeRank(b.value));
                  return r != 0 ? r : a.key.compareTo(b.key);
                }))
                .map((e) => e.value)
                .toList()
          : urls;
      final parsed = SingboxDNSTryParseList(ordered, groupDetour, resolver);
      if (parsed.error != null) throw parsed.error!;
      final servers = parsed.data!;
      servers.first.tag = groupTag;
      return servers.map((s) => s.toJson()).toList();
    }

    try {
      final dns = SingboxDNS()
        ..strategy = settings.ipStrategy
        ..finalServer = 'dns-proxy';
      // The three groups are parsed independently, and the default
      // lists overlap (e.g. udp://223.6.6.6 is in resolver, direct
      // AND outbound lists for CN), so the same derived tag can be
      // produced by several groups. Official sing-box refuses to
      // start on duplicate DNS server tags, so merge here: identical
      // config under one tag collapses to one server; a different
      // config under a taken tag is renamed (never silently dropped,
      // and group primary tags dns-resolver/dns-direct/dns-proxy —
      // the ones rules/final refer to — always keep their name).
      final indexByTag = <String, int>{};
      void addServer(Map<String, dynamic> server, {bool primary = false}) {
        final tag = server['tag']?.toString() ?? '';
        if (tag.isEmpty) return;
        final existingIndex = indexByTag[tag];
        if (existingIndex == null) {
          indexByTag[tag] = dns.servers.length;
          dns.servers.add(server);
          return;
        }
        final existing = dns.servers[existingIndex] as Map<String, dynamic>;
        if (_sameConfig(existing, server)) return; // identical: merge
        if (primary) {
          // A fallback extra squatted on a primary tag: rename the
          // extra, the primary keeps the referenced name.
          final renamed = _freeTag(tag, indexByTag.keys.toSet());
          existing['tag'] = renamed;
          indexByTag[renamed] = existingIndex;
          indexByTag[tag] = dns.servers.length;
          dns.servers.add(server);
          return;
        }
        final renamed = _freeTag(tag, indexByTag.keys.toSet());
        server['tag'] = renamed;
        indexByTag[renamed] = dns.servers.length;
        dns.servers.add(server);
      }

      void addGroup(List<dynamic> group) {
        for (var i = 0; i < group.length; i++) {
          addServer(
            Map<String, dynamic>.from(group[i] as Map),
            primary: i == 0,
          );
        }
      }

      // Direct-routed DNS groups get NO detour: a detour to the empty
      // built-in direct outbound makes official sing-box refuse to
      // start ("detour to an empty direct outbound makes no sense"),
      // which `sing-box check` does not catch. Null detour is the
      // same direct routing.
      addGroup(
        parseGroup(
          settings.resolverDns,
          resolverTag,
          null,
          preferUdpPrimary: true,
        ),
      );
      addGroup(parseGroup(settings.directDns, 'dns-direct', null));
      addGroup(
        parseGroup(
          proxyDnsUrls ?? settings.proxyDns,
          'dns-proxy',
          detour == kOutboundTagDirect ? null : detour,
        ),
      );
      if (settings.dnsProxyResolveMode == 'fakeip') {
        addServer({
          'type': 'fakeip',
          'tag': 'dns-fakeip',
          'inet4_range': '198.18.0.0/15',
          'inet6_range': 'fc00::/18',
        }, primary: true);
        dns.rules.add({
          'query_type': ['A', 'AAAA'],
          'server': 'dns-fakeip',
        });
      }
      // Local names must stay local even though the resolver
      // primary is now a public UDP server (localhost via
      // 223.6.6.6 would NXDOMAIN / leak).
      addServer({'type': 'local', 'tag': 'dns-local'}, primary: true);
      addServer({
        'type': 'hosts',
        'tag': 'dns-hosts',
        'predefined': {
          'localhost': ['127.0.0.1'],
        },
      }, primary: true);
      // (Separate rules: different fields in one rule are ANDed.)
      dns.rules.insert(0, {
        'domain_suffix': ['.local', '.lan', '.home'],
        'server': 'dns-local',
      });
      dns.rules.insert(0, {
        'domain': ['localhost'],
        'server': 'dns-hosts',
      });
      // Resolving outbound server hostnames must not depend on the proxy
      // itself being up.
      dns.rules.insert(2, {'outbound': 'any', 'server': resolverTag});
      if (settings.dnsProxyResolveMode == 'direct') {
        dns.finalServer = 'dns-direct';
      }
      // Every referenced DNS server tag must exist, or the core
      // refuses to start; fail here with a readable reason instead.
      final serverTags = indexByTag.keys.toSet();
      final referenced = <String>{
        dns.finalServer,
        for (final rule in dns.rules)
          if (rule is Map && rule['server'] != null) rule['server'].toString(),
        for (final server in dns.servers)
          if (server is Map && server['domain_resolver'] is Map)
            (server['domain_resolver'] as Map)['server'].toString(),
      };
      final missing = referenced.difference(serverTags);
      if (missing.isNotEmpty) {
        return ReturnResult(
          error: ReturnResultError('DNS 配置引用了不存在的服务器: ${missing.join(', ')}'),
        );
      }
      return ReturnResult(data: dns);
    } on ReturnResultError catch (e) {
      return ReturnResult(error: e);
    }
  }

  static List<dynamic> inbounds(bool tunMode, SingboxExportType type) {
    final result = <dynamic>[];
    if (tunMode && type == SingboxExportType.karing) {
      final tun = SingboxInboundTunOptions()
        ..address = settings.tunAddress
        ..mtu = settings.tunMtu
        ..stack = settings.tunStack
        ..autoRoute = settings.tunAutoRoute
        ..strictRoute = settings.tunStrictRoute
        ..includePackage = settings.tunIncludePackage
        ..excludePackage = settings.tunExcludePackage;
      result.add(tun);
    }
    result.add({
      'type': 'mixed',
      'tag': 'mixed-in',
      'listen': settings.host,
      'listen_port': settings.mixedRulePort,
    });
    result.add({
      'type': 'mixed',
      'tag': 'mixed-direct-in',
      'listen': settings.host,
      'listen_port': settings.mixedDirectPort,
    });
    result.add({
      'type': 'mixed',
      'tag': 'mixed-forward-in',
      'listen': settings.host,
      'listen_port': settings.mixedForwardPort,
    });
    return result;
  }

  /// Assemble the outbound list: node outbounds + direct/block + the
  /// urltest auto-select group(s). [selectOutboundTags] are the members
  /// of the main urltest group; [selectOutbound] is the currently
  /// selected outbound (may be the urltest placeholder or a node).
  /// Remaining parameters mirror the historical signature and are
  /// currently unused (chain/front/post proxy: not silently faked).
  static ReturnResult<List<dynamic>> outbounds(
    String currentTag,
    Set<String> selectOutboundTags,
    Map<dynamic, dynamic> urltestGroups,
    dynamic selectOutbound,
    List<dynamic> allOutbounds,
    dynamic diversionOutbounds,
    Map<dynamic, dynamic> extra,
    List<dynamic> chain,
    dynamic frontProxy,
    dynamic postProxy,
    SingboxExportType type,
  ) {
    final byTag = <String, Map<String, dynamic>>{};
    // Original tag -> emitted tags. Subscriptions can carry duplicate
    // node names, and a node can even be named like a built-in
    // (direct/block/urltest). Official sing-box rejects duplicate
    // outbound tags, and silently overwriting would drop a node, so
    // identical duplicates merge and different ones are renamed
    // (tag-2, ...); group membership expands to all variants.
    final variants = <String, List<String>>{};
    final reservedTags = <String>{
      kOutboundTagSelector,
      kOutboundTagUrltest,
      kOutboundTagDirect,
      kOutboundTagBlock,
      for (final remark in settings.customUrltests.keys)
        '$kOutboundTagUrltest-$remark',
      for (final group in settings.servicePlan?.groups ?? const [])
        group.selectorTag,
    };
    void addOutbound(dynamic o) {
      if (o is Map) {
        final map = Map<String, dynamic>.from(o);
        final tag = map['tag']?.toString() ?? '';
        final t = map['type']?.toString() ?? '';
        if (tag.isEmpty) return;
        if (t == 'urltest' || t == 'selector') return; // rebuilt below
        final existing = byTag[tag];
        if (existing != null && _sameConfig(existing, map)) return;
        var emittedTag = tag;
        if (existing != null || reservedTags.contains(tag)) {
          emittedTag = _freeTag(tag, {...byTag.keys, ...reservedTags});
          map['tag'] = emittedTag;
        }
        byTag[emittedTag] = map;
        (variants[tag] ??= []).add(emittedTag);
      }
    }

    List<String> expandTags(Iterable<String> tags) => [
      for (final tag in tags) ...(variants[tag] ?? [tag]),
    ];

    for (final o in allOutbounds) {
      addOutbound(o);
    }
    addOutbound(selectOutbound);

    final nodeTags = byTag.keys
        .where((t) => t != kOutboundTagDirect && t != kOutboundTagBlock)
        .toList();
    if (nodeTags.isEmpty) {
      return ReturnResult(
        error: ReturnResultError('没有可用的节点出站（订阅为空或节点全部不受官方核心支持），拒绝生成假装已连接的配置'),
      );
    }
    byTag[kOutboundTagDirect] = {'type': 'direct', 'tag': kOutboundTagDirect};
    byTag[kOutboundTagBlock] = {'type': 'block', 'tag': kOutboundTagBlock};

    // Dialer detours (chain/front proxy) must reference an outbound
    // that is actually in the config. A detour to the empty built-in
    // direct outbound is default routing and is omitted; a detour to
    // a removed/renamed node would make the core refuse to start, so
    // remap renamed variants and drop dangling references instead of
    // emitting a config that cannot start.
    final validDetourTags = {...byTag.keys, ...reservedTags};
    for (final map in byTag.values) {
      final detour = map['detour']?.toString() ?? '';
      if (detour.isEmpty) continue;
      if (detour == kOutboundTagDirect || detour == map['tag']) {
        map.remove('detour');
      } else if (!validDetourTags.contains(detour)) {
        final renamed = variants[detour];
        if (renamed != null && renamed.isNotEmpty) {
          map['detour'] = renamed.first;
        } else {
          map.remove('detour');
        }
      }
    }

    Map<String, dynamic> urltestGroup(String tag, List<String> members) => {
      'type': 'urltest',
      'tag': tag,
      'outbounds': members,
      'url': settings.urlTestUrl,
      'interval': settings.urlTestInterval,
      'tolerance': settings.urlTestTolerance,
      if (settings.urlTestIdleTimeout.isNotEmpty)
        'idle_timeout': settings.urlTestIdleTimeout,
    };

    final result = <dynamic>[];
    final selectedExpanded = expandTags(selectOutboundTags).toSet();
    var mainMembers = selectOutboundTags.isEmpty
        ? nodeTags
        : nodeTags.where(selectedExpanded.contains).toList();
    // Slim the core urltest group to the candidate subset the app
    // layer picked (<=40): probing 600+ members per round never
    // finishes, so the core picked from a partial round.
    if (settings.urltestMembers.isNotEmpty) {
      final subset = expandTags(settings.urltestMembers).toSet();
      final slimmed = mainMembers.where(subset.contains).toList();
      if (slimmed.isNotEmpty) mainMembers = slimmed;
    }
    // An exit dialed through urltest (home carrier) can never be a
    // urltest member itself (dial loop).
    mainMembers = mainMembers
        .where((tag) => byTag[tag]?['detour'] != kOutboundTagUrltest)
        .toList();
    // MASQUE (warp-masque) never joins the core latency-only
    // urltest: unmeasured/slow MASQUE must not squat as the final
    // outbound. It earns traffic only through the service-group
    // bandwidth race / manual pick (YouTube etc.).
    mainMembers.remove('warp-masque');
    result.add(
      urltestGroup(
        kOutboundTagUrltest,
        mainMembers.isEmpty
            ? nodeTags
                  .where((tag) => byTag[tag]?['detour'] != kOutboundTagUrltest)
                  .toList()
            : mainMembers,
      ),
    );
    // Service-group selectors: members filtered to emitted tags;
    // a group left with only the urltest fallback is not emitted
    // (its route rule is skipped the same way in route()).
    final plan = settings.servicePlan;
    if (plan != null) {
      for (final group in plan.groups) {
        final members = expandTags(
          group.members.map((m) => m.tag),
        ).where(byTag.containsKey).toList();
        if (members.isEmpty) continue;
        result.add({
          'type': 'selector',
          'tag': group.selectorTag,
          'outbounds': [...members, kOutboundTagUrltest],
          'default': members.contains(group.defaultTag)
              ? group.defaultTag
              : members.first,
        });
      }
    }
    settings.customUrltests.forEach((remark, members) {
      final valid = expandTags(members).where(byTag.containsKey).toList();
      if (valid.isNotEmpty && remark != kOutboundTagUrltest) {
        result.add(urltestGroup('$kOutboundTagUrltest-$remark', valid));
      }
    });
    result.addAll(byTag.values);
    return ReturnResult(data: result);
  }

  /// Official sing-box treats wireguard/tailscale as endpoints, not
  /// outbounds. Moves them out of [outbounds] (mutates the list) and
  /// returns them as the endpoints list.
  static List<dynamic> endpoints(List<dynamic> outbounds) {
    final result = <dynamic>[];
    // Endpoints share the tag namespace with outbounds in the core;
    // outbounds() already emits unique tags, but dedupe here too so a
    // standalone caller cannot produce a config the core rejects.
    const endpointTypes = {'wireguard', 'tailscale', 'openvpn-client'};
    final remainingTags = <String>{
      for (final o in outbounds)
        if (o is Map && !endpointTypes.contains(o['type']) && o['tag'] != null)
          o['tag'].toString(),
    };
    final byTag = <String, Map<String, dynamic>>{};
    outbounds.removeWhere((o) {
      if (o is Map && endpointTypes.contains(o['type'])) {
        final map = Map<String, dynamic>.from(o);
        final tag = map['tag']?.toString() ?? '';
        if (tag.isNotEmpty) {
          final existing = byTag[tag];
          if (existing != null && _sameConfig(existing, map)) {
            return true; // identical duplicate: merge
          }
          if (existing != null || remainingTags.contains(tag)) {
            map['tag'] = _freeTag(tag, {...byTag.keys, ...remainingTags});
          }
          byTag[map['tag'].toString()] = map;
        }
        result.add(map);
        return true;
      }
      return false;
    });
    // Same detour audit as outbounds(): no detour to the empty direct
    // outbound, no dangling detour references.
    final validDetourTags = {
      ...remainingTags,
      ...byTag.keys,
      kOutboundTagUrltest,
    };
    for (final map in result.cast<Map<String, dynamic>>()) {
      final detour = map['detour']?.toString() ?? '';
      if (detour.isEmpty) continue;
      if (detour == kOutboundTagDirect ||
          detour == map['tag'] ||
          !validDetourTags.contains(detour)) {
        map.remove('detour');
      }
    }
    return result;
  }

  /// Route section. The four leading strings are local rule-set
  /// directories (geosite/geoip/acl) plus a spare; empty means rule-sets
  /// cannot be defined locally and those conditions are skipped with a
  /// warning instead of emitting references the core cannot load.
  static SingboxRoute route(
    String geositeDir,
    String geoipDir,
    String aclDir,
    String spare,
    dynamic sitecodesHash,
    dynamic ipcodesHash,
    dynamic aclcodesHash,
    bool tunMode,
    List<dynamic> allOutbounds,
    Map<dynamic, dynamic> extra,
    dynamic diversionExtra,
    List<Tuple3<DiversionRulesGroup, ProxyConfig, List<String>>>
    diversionGroups,
    List<dynamic> inbounds,
    SingboxDNS? dns,
    dynamic a,
    dynamic b,
    dynamic c,
    String groupid,
    SingboxExportType type,
  ) {
    final route = SingboxRoute()
      ..finalOutbound = settings.finalOutboundTag.isEmpty
          ? kOutboundTagUrltest
          : settings.finalOutboundTag
      ..defaultDomainResolver = 'dns-resolver';

    // DNS hijack + sniffing first (official 1.11+ action form).
    route.rules.add({'action': 'sniff'});
    route.rules.add({'protocol': 'dns', 'action': 'hijack-dns'});
    route.rules.add({
      'inbound': ['mixed-direct-in'],
      'outbound': kOutboundTagDirect,
    });
    // Private-direct is added after the service-group rules below:
    // a named service domain must follow its group even when it
    // resolves to a private/anycast address.

    final dirs = {
      'geosite': geositeDir.isNotEmpty ? geositeDir : settings.geositeDir,
      'geoip': geoipDir.isNotEmpty ? geoipDir : settings.geoipDir,
      'acl': aclDir.isNotEmpty ? aclDir : settings.aclDir,
    };
    // Rule-set definitions by emitted tag. A built-in, a remote URL
    // and a subscription definition can all derive the same tag with
    // different content; the core rejects duplicate tags and a rule
    // must reference the definition it meant, so identical
    // definitions merge and different ones are renamed.
    final ruleSetDefsByTag = <String, Map<String, dynamic>>{};
    String registerRuleSet(Map<String, dynamic> definition) {
      final tag = definition['tag'].toString();
      final existing = ruleSetDefsByTag[tag];
      if (existing == null) {
        ruleSetDefsByTag[tag] = definition;
        route.ruleSet.add(definition);
        return tag;
      }
      if (_sameConfig(existing, definition)) return tag;
      final renamed = _freeTag(tag, ruleSetDefsByTag.keys.toSet());
      definition['tag'] = renamed;
      ruleSetDefsByTag[renamed] = definition;
      route.ruleSet.add(definition);
      return renamed;
    }

    String outboundTagFor(ProxyConfig pc) {
      if (pc.groupid == kOutboundTypeUrltest &&
          pc.tag.isNotEmpty &&
          pc.tag != kOutboundTagUrltest) {
        return '$kOutboundTagUrltest-${pc.tag}';
      }
      if (pc.tag.isNotEmpty) return pc.tag;
      return route.finalOutbound;
    }

    // A rule (or route.final) referencing an outbound that is not in
    // the config makes the core refuse to start. Diversion entries
    // can point at nodes/groups that were since removed or emptied,
    // so validate against what outbounds() will emit and fall back
    // to the final outbound with a warning instead of emitting a
    // dangling reference.
    final knownOutboundTags = <String>{
      kOutboundTagSelector,
      kOutboundTagUrltest,
      kOutboundTagDirect,
      kOutboundTagBlock,
      for (final remark in settings.customUrltests.keys)
        '$kOutboundTagUrltest-$remark',
      for (final group in settings.servicePlan?.groups ?? const [])
        group.selectorTag,
      for (final o in allOutbounds)
        if (o is Map && o['tag'] != null) o['tag'].toString(),
    };
    String resolveOutboundTag(String tag, String context) {
      if (knownOutboundTags.contains(tag)) return tag;
      route.warnings.add(
        '$context references unknown outbound "$tag", '
        'falling back to ${route.finalOutbound}',
      );
      return route.finalOutbound;
    }

    if (!knownOutboundTags.contains(route.finalOutbound)) {
      route.warnings.add(
        'route.final references unknown outbound '
        '"${route.finalOutbound}", falling back to $kOutboundTagUrltest',
      );
      route.finalOutbound = kOutboundTagUrltest;
    }

    // Service-group rules BEFORE diversion (incl. CN direct): a
    // service domain must never be judged direct by anycast IP.
    // Groups whose selector was not emitted (no real exit left)
    // are skipped so traffic falls through to the normal final.
    final servicePlan = settings.servicePlan;
    if (servicePlan != null) {
      final emittedTags = <String>{
        for (final o in allOutbounds)
          if (o is Map && o['tag'] != null) o['tag'].toString(),
      };
      for (final group in servicePlan.groups) {
        final hasRealMember = group.members.any(
          (m) => emittedTags.contains(m.tag),
        );
        if (!hasRealMember) {
          route.warnings.add(
            'service group ${group.group.id} skipped: no member in config',
          );
          continue;
        }
        route.rules.addAll(group.rulesJson());
      }
    }
    if (settings.privateDirect && !settings.proxyAll) {
      route.rules.add({'ip_is_private': true, 'outbound': kOutboundTagDirect});
    }

    for (final group in diversionGroups) {
      final rules = group.item1;
      final isFinalGroup = rules.groupid == 'final';
      if (isFinalGroup) {
        // The "final" diversion entry chooses route.final; it is not a
        // match rule. Only an explicit user choice may make it direct.
        route.finalOutbound = resolveOutboundTag(
          outboundTagFor(group.item2),
          'final diversion group',
        );
        continue;
      }
      final rule = <String, dynamic>{};
      void addList(String key, List<dynamic> values) {
        final cleaned = values
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList();
        if (cleaned.isNotEmpty) rule[key] = cleaned;
      }

      addList('inbound', rules.inbound);
      addList('domain', rules.domain);
      addList('domain_suffix', rules.domainSuffix);
      addList('domain_keyword', rules.domainKeyword);
      addList('domain_regex', rules.domainRegex);
      addList('ip_cidr', rules.ipCidr);
      addList('package_name', rules.packageName);
      addList('package_name_regex', rules.packageNameRegex);
      addList('process_name', rules.processName);
      addList('process_path', rules.processPath);
      addList('process_path_regex', rules.processDir);
      addList('network', rules.network);
      addList('protocol', rules.protocol);
      addList('wifi_ssid', rules.wifiSsid);
      addList('wifi_bssid', rules.wifiBssid);
      if (rules.port.isNotEmpty) rule['port'] = rules.port;
      addList('port_range', rules.portRange);
      if (rules.ipVersion == 4 || rules.ipVersion == 6) {
        rule['ip_version'] = rules.ipVersion;
      }

      final ruleSetTags = <String>[];
      void addRuleSetTag(String tag) {
        if (!ruleSetTags.contains(tag)) ruleSetTags.add(tag);
      }

      // Built-in local rule-set, e.g. geosite:cn -> <geositeDir>/cn.srs
      // (the bundled asset is assets/datas/geosite/cn.srs; VPNService
      // copies it to the runtime dir). Missing dir/file = skip with a
      // warning, never emit a path the core cannot load.
      void addBuiltIn(String entry) {
        final sep = entry.indexOf(':');
        final kind = entry.substring(0, sep).trim().toLowerCase();
        final name = entry.substring(sep + 1).trim();
        if (!dirs.containsKey(kind) ||
            name.isEmpty ||
            name.contains('/') ||
            name.contains('\\') ||
            name.contains('..')) {
          route.warnings.add(
            'rule-set "$entry" skipped: not a valid geosite:/geoip:/acl: name',
          );
          return;
        }
        final dir = dirs[kind]!;
        if (dir.isEmpty) {
          route.warnings.add(
            'rule-set $kind:$name skipped: no local rule-set directory configured',
          );
          return;
        }
        final filePath = '$dir/$name.srs';
        final exists = settings.ruleSetFileExists;
        if (exists != null && !exists(filePath)) {
          route.warnings.add(
            'rule-set $kind:$name skipped: local file $filePath does not exist',
          );
          return;
        }
        addRuleSetTag(
          registerRuleSet({
            'type': 'local',
            'tag': '$kind-$name',
            'format': 'binary',
            'path': filePath,
          }),
        );
      }

      for (final entry in rules.ruleSetBuildIn) {
        if (entry.trim().isEmpty) continue;
        if (!entry.contains(':')) {
          route.warnings.add(
            'rule-set "$entry" skipped: built-in rule-sets must be '
            'geosite:/geoip:/acl: names',
          );
          continue;
        }
        addBuiltIn(entry.trim());
      }
      for (final rawEntry in rules.ruleSet) {
        final entry = rawEntry.trim();
        if (entry.isEmpty) continue;
        if (entry.startsWith('https://') || entry.startsWith('http://')) {
          // Remote rule-set URL (.srs binary or .json source).
          final uri = Uri.tryParse(entry);
          final derived = uri == null
              ? null
              : ServerDiversionGroupRuleSetItem.getTagFromUrl(uri);
          if (uri == null || derived == null) {
            route.warnings.add(
              'rule-set "$entry" skipped: cannot derive a tag from the URL',
            );
            continue;
          }
          // Same URL referenced twice shares one definition; a
          // different definition deriving the same tag is renamed.
          addRuleSetTag(
            registerRuleSet({
              'type': 'remote',
              'tag': derived,
              'format': entry.toLowerCase().contains('.json')
                  ? 'source'
                  : 'binary',
              'url': entry,
            }),
          );
          continue;
        }
        final sep = entry.indexOf(':');
        if (sep > 0 && dirs.containsKey(entry.substring(0, sep).trim())) {
          addBuiltIn(entry);
          continue;
        }
        // Tag referencing a subscription-carried definition.
        Map<String, dynamic>? definition;
        for (final extra in settings.extraRuleSets) {
          if (extra['tag']?.toString() == entry) {
            definition = extra;
            break;
          }
        }
        if (definition == null) {
          route.warnings.add(
            'rule-set "$entry" skipped: no definition found '
            '(not a URL, built-in name, or subscription rule-set)',
          );
          continue;
        }
        final type = definition['type']?.toString() ?? 'remote';
        if (type == 'remote' && (definition['url']?.toString() ?? '').isEmpty) {
          route.warnings.add(
            'rule-set "$entry" skipped: remote definition has no URL',
          );
          continue;
        }
        if (type == 'local') {
          final localPath = definition['path']?.toString() ?? '';
          final exists = settings.ruleSetFileExists;
          if (localPath.isEmpty || (exists != null && !exists(localPath))) {
            route.warnings.add(
              'rule-set "$entry" skipped: local file $localPath does not exist',
            );
            continue;
          }
        }
        // download_detour to the empty direct outbound is default
        // routing (omit); a dangling reference would stop the core
        // from starting, so drop it with a warning.
        var downloadDetour = definition['download_detour']?.toString() ?? '';
        if (downloadDetour == kOutboundTagDirect) downloadDetour = '';
        if (downloadDetour.isNotEmpty &&
            !knownOutboundTags.contains(downloadDetour)) {
          route.warnings.add(
            'rule-set "$entry" download_detour references unknown '
            'outbound "$downloadDetour", downloading direct instead',
          );
          downloadDetour = '';
        }
        addRuleSetTag(
          registerRuleSet({
            'type': type,
            'tag': entry,
            'format': definition['format']?.toString() ?? 'binary',
            if (definition['url'] != null) 'url': definition['url'],
            if (definition['path'] != null) 'path': definition['path'],
            if (downloadDetour.isNotEmpty) 'download_detour': downloadDetour,
            if (definition['update_interval'] != null)
              'update_interval': definition['update_interval'],
          }),
        );
      }
      if (ruleSetTags.isNotEmpty) rule['rule_set'] = ruleSetTags;
      if (rule.isEmpty) continue;
      final outbound = resolveOutboundTag(
        outboundTagFor(group.item2),
        'diversion group "${rules.name}"',
      );
      // Modified-core rules invert individual fields; official sing-box
      // inverts a whole (sub-)rule. A logical AND of sub-rules expresses
      // the same thing without dropping the inversion silently.
      final inverted = rules.invert.toSet();
      if (inverted.isEmpty) {
        rule['outbound'] = outbound;
        route.rules.add(rule);
      } else {
        final subRules = <dynamic>[];
        final plain = <String, dynamic>{};
        rule.forEach((key, value) {
          if (inverted.contains(key)) {
            subRules.add({key: value, 'invert': true});
          } else {
            plain[key] = value;
          }
        });
        if (plain.isNotEmpty) subRules.insert(0, plain);
        route.rules.add({
          'type': 'logical',
          'mode': 'and',
          'rules': subRules,
          'outbound': outbound,
        });
      }
    }
    return route;
  }

  /// experimental section: clash_api is what ClashApi / zashboard talk to.
  static Map<String, dynamic> experimental() => {
    'clash_api': {
      'external_controller': '127.0.0.1:${settings.controlPort}',
      if (settings.clashSecret.isNotEmpty) 'secret': settings.clashSecret,
      'default_mode': 'rule',
    },
    'cache_file': {'enabled': true},
  };
}
