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
import 'package:karing/app/runtime/return_result.dart';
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

  String urlTestUrl = kRealSiteUrlTestUrl;
  String urlTestInterval = '3m';
  int urlTestTolerance = 50;
  String urlTestIdleTimeout = '30m';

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
  // When non-empty, urltest groups containing this tag are pinned to
  // just it. Set by post-connect validation after it proves this
  // candidate opens a real site but the urltest group's current pick
  // does not (or is unknown), so traffic really uses the validated
  // node. Cleared on the next ordinary setServer.
  String pinnedUrltestTag = '';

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
  };

  static const Set<String> _internalRawKeys = {
    'groupid',
    'index',
    'latency',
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
    final Map<String, dynamic> outbound;
    if (raw.isNotEmpty) {
      outbound = {};
      raw.forEach((k, v) {
        final key = k.toString();
        if (_internalRawKeys.contains(key)) return;
        if (v == null) return;
        outbound[key] = v;
      });
    } else {
      outbound = {};
    }
    outbound['type'] = type;
    outbound['tag'] = server.tag;
    if (server.server.isNotEmpty) {
      outbound['server'] = server.server;
    }
    if (server.serverport > 0) {
      outbound['server_port'] = server.serverport;
    }
    final needsServer = !{'wireguard', 'tailscale', 'tor'}.contains(type);
    if (needsServer &&
        (outbound['server'] == null || outbound['server'].toString().isEmpty)) {
      return null;
    }
    return outbound;
  }

  static dynamic ntp() {
    if (!settings.ntpEnable) return null;
    return {
      'enabled': true,
      'server': settings.ntpServer,
      'server_port': settings.ntpPort,
      'interval': '30m',
      'detour': kOutboundTagDirect,
    };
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
      String? groupDetour,
    ) {
      // First server gets the stable group tag (dns.final / rules refer
      // to it); extra servers keep their derived tags as fallbacks.
      final parsed = SingboxDNSTryParseList(urls, groupDetour, resolver);
      if (parsed.error != null) throw parsed.error!;
      final servers = parsed.data!;
      servers.first.tag = groupTag;
      return servers.map((s) => s.toJson()).toList();
    }

    try {
      final dns = SingboxDNS()
        ..strategy = settings.ipStrategy
        ..finalServer = 'dns-proxy';
      dns.servers.addAll(
        parseGroup(settings.resolverDns, resolverTag, kOutboundTagDirect),
      );
      dns.servers.addAll(
        parseGroup(settings.directDns, 'dns-direct', kOutboundTagDirect),
      );
      dns.servers.addAll(
        parseGroup(
          proxyDnsUrls ?? settings.proxyDns,
          'dns-proxy',
          detour == kOutboundTagDirect ? kOutboundTagDirect : detour,
        ),
      );
      if (settings.dnsProxyResolveMode == 'fakeip') {
        dns.servers.add({
          'type': 'fakeip',
          'tag': 'dns-fakeip',
          'inet4_range': '198.18.0.0/15',
          'inet6_range': 'fc00::/18',
        });
        dns.rules.add({
          'query_type': ['A', 'AAAA'],
          'server': 'dns-fakeip',
        });
      }
      // Resolving outbound server hostnames must not depend on the proxy
      // itself being up.
      dns.rules.insert(0, {'outbound': 'any', 'server': resolverTag});
      if (settings.dnsProxyResolveMode == 'direct') {
        dns.finalServer = 'dns-direct';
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
    void addOutbound(dynamic o) {
      if (o is Map) {
        final map = Map<String, dynamic>.from(o);
        final tag = map['tag']?.toString() ?? '';
        final t = map['type']?.toString() ?? '';
        if (tag.isEmpty) return;
        if (t == 'urltest' || t == 'selector') return; // rebuilt below
        byTag[tag] = map;
      }
    }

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

    Map<String, dynamic> urltestGroup(String tag, List<String> members) => {
      'type': 'urltest',
      'tag': tag,
      // Validation pin: a single-member group routes exactly through
      // the candidate proven to open a real site.
      'outbounds':
          settings.pinnedUrltestTag.isNotEmpty &&
              members.contains(settings.pinnedUrltestTag)
          ? [settings.pinnedUrltestTag]
          : members,
      'url': settings.urlTestUrl,
      'interval': settings.urlTestInterval,
      'tolerance': settings.urlTestTolerance,
      'idle_timeout': settings.urlTestIdleTimeout,
    };

    final result = <dynamic>[];
    final mainMembers = selectOutboundTags.isEmpty
        ? nodeTags
        : nodeTags.where(selectOutboundTags.contains).toList();
    result.add(
      urltestGroup(
        kOutboundTagUrltest,
        mainMembers.isEmpty ? nodeTags : mainMembers,
      ),
    );
    settings.customUrltests.forEach((remark, members) {
      final valid = members.where(byTag.containsKey).toList();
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
    outbounds.removeWhere((o) {
      if (o is Map && (o['type'] == 'wireguard' || o['type'] == 'tailscale')) {
        result.add(o);
        return true;
      }
      return false;
    });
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
    if (settings.privateDirect && !settings.proxyAll) {
      route.rules.add({'ip_is_private': true, 'outbound': kOutboundTagDirect});
    }

    final dirs = {
      'geosite': geositeDir.isNotEmpty ? geositeDir : settings.geositeDir,
      'geoip': geoipDir.isNotEmpty ? geoipDir : settings.geoipDir,
      'acl': aclDir.isNotEmpty ? aclDir : settings.aclDir,
    };
    final definedRuleSets = <String>{};

    String outboundTagFor(ProxyConfig pc) {
      if (pc.groupid == kOutboundTypeUrltest &&
          pc.tag.isNotEmpty &&
          pc.tag != kOutboundTagUrltest) {
        return '$kOutboundTagUrltest-${pc.tag}';
      }
      if (pc.tag.isNotEmpty) return pc.tag;
      return route.finalOutbound;
    }

    for (final group in diversionGroups) {
      final rules = group.item1;
      final isFinalGroup = rules.groupid == 'final';
      if (isFinalGroup) {
        // The "final" diversion entry chooses route.final; it is not a
        // match rule. Only an explicit user choice may make it direct.
        route.finalOutbound = outboundTagFor(group.item2);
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
        final tag = '$kind-$name';
        if (definedRuleSets.add(tag)) {
          route.ruleSet.add({
            'type': 'local',
            'tag': tag,
            'format': 'binary',
            'path': filePath,
          });
        }
        addRuleSetTag(tag);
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
          var tag = derived;
          var suffix = 2;
          // Same tag from a different URL gets a suffixed definition;
          // the same URL referenced twice shares one.
          while (definedRuleSets.contains(tag) &&
              !route.ruleSet.any(
                (d) => d is Map && d['tag'] == tag && d['url'] == entry,
              )) {
            tag = '$derived-${suffix++}';
          }
          if (definedRuleSets.add(tag)) {
            route.ruleSet.add({
              'type': 'remote',
              'tag': tag,
              'format': entry.toLowerCase().contains('.json')
                  ? 'source'
                  : 'binary',
              'url': entry,
            });
          }
          addRuleSetTag(tag);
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
        if (definedRuleSets.add(entry)) {
          route.ruleSet.add({
            'type': type,
            'tag': entry,
            'format': definition['format']?.toString() ?? 'binary',
            if (definition['url'] != null) 'url': definition['url'],
            if (definition['path'] != null) 'path': definition['path'],
            if (definition['download_detour'] != null)
              'download_detour': definition['download_detour'],
            if (definition['update_interval'] != null)
              'update_interval': definition['update_interval'],
          });
        }
        addRuleSetTag(entry);
      }
      if (ruleSetTags.isNotEmpty) rule['rule_set'] = ruleSetTags;
      if (rule.isEmpty) continue;
      final outbound = outboundTagFor(group.item2);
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
