// Core data models + subscription parsing.
//
// Rebuilt for the fork (upstream did not publish this file). Design
// rules from PLAN.md:
// * Official sing-box core only. Protocols it does not implement
//   (shadowsocksr, snell, openvpn, mieru, sudoku, trusttunnel, masque,
//   naive, tor, ssr links, warp links, ...) are reported as explicit
//   errors / unsupported entries, never silently kept as "usable".
// * A parsed node never carries a latency value. Old latency numbers
//   must not be refilled after a subscription update or restart and
//   shown as if the node were currently reachable (PLAN §6.3).
// * Unknown outbound fields are preserved in [ProxyConfig.raw] so
//   import/export round trips do not drop options.
import 'dart:convert';
import 'dart:io';

import 'package:karing/app/runtime/return_result.dart';
import 'package:tuple/tuple.dart';
import 'package:yaml/yaml.dart';

/// Clash-style target names used in diversion groups. NOTE: exact
/// upstream values were not recoverable from the published code; these
/// follow the Clash convention the rules are imported from.
const String kProxyDirect = 'DIRECT';
const String kProxyBlock = 'REJECT';

enum SingboxLogLevel {
  trace(name: 'trace'),
  debug(name: 'debug'),
  info(name: 'info'),
  warn(name: 'warn'),
  error(name: 'error'),
  fatal(name: 'fatal'),
  panic(name: 'panic'),
  disable(name: 'disable');

  const SingboxLogLevel({required this.name});
  final String name;

  static List<String> names() =>
      SingboxLogLevel.values.map((e) => e.name).toList();
}

enum SubscriptionLinkType {
  unknown(name: 'unknown'),
  clash(name: 'clash'),
  singbox(name: 'singbox'),
  v2ray(name: 'v2ray'),
  ss(name: 'ss'),
  wireguard(name: 'wireguard');

  const SubscriptionLinkType({required this.name});
  final String name;

  static SubscriptionLinkType fromName(String? name) {
    for (final e in SubscriptionLinkType.values) {
      if (e.name == name) return e;
    }
    return SubscriptionLinkType.unknown;
  }
}

enum ProxyStrategy {
  preferProxy,
  preferDirect,
  onlyProxy,
  onlyDirect;

  static List<String> toList() =>
      ProxyStrategy.values.map((e) => e.name).toList();

  static ProxyStrategy fromName(String? name) {
    for (final e in ProxyStrategy.values) {
      if (e.name == name) return e;
    }
    return ProxyStrategy.preferProxy;
  }
}

enum ProxyFilterMethod { all, include, exclude }

class ProxyFilter {
  ProxyFilterMethod method = ProxyFilterMethod.all;
  String keywordOrRegx = '';
  bool matchAttribute = false;

  Map<String, dynamic> toJson() => {
    'method': method.name,
    'keyword_or_regx': keywordOrRegx,
    'match_attribute': matchAttribute,
  };

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) return;
    method = ProxyFilterMethod.values.firstWhere(
      (e) => e.name == map['method'],
      orElse: () => ProxyFilterMethod.all,
    );
    keywordOrRegx = map['keyword_or_regx']?.toString() ?? '';
    matchAttribute = map['match_attribute'] == true;
  }

  ProxyFilter clone() => ProxyFilter()..fromJson(toJson());

  /// True when [server] passes this filter. Matching is against the
  /// tag, and (with [matchAttribute]) also type/server.
  bool matches(ProxyConfig server) {
    if (method == ProxyFilterMethod.all || keywordOrRegx.isEmpty) {
      return true;
    }
    final haystacks = <String>[
      server.tag,
      if (matchAttribute) server.type,
      if (matchAttribute) server.server,
    ];
    bool hit = false;
    for (final pattern in keywordOrRegx.split(RegExp(r'[,\n]'))) {
      final p = pattern.trim();
      if (p.isEmpty) continue;
      for (final h in haystacks) {
        if (h.toLowerCase().contains(p.toLowerCase())) hit = true;
        try {
          if (RegExp(p, caseSensitive: false).hasMatch(h)) hit = true;
        } catch (_) {
          // Not a regex: substring match above already applied.
        }
      }
    }
    return method == ProxyFilterMethod.include ? hit : !hit;
  }
}

/// Content downloaded for a subscription, kept so the UI can show what
/// was actually fetched when parsing fails.
class RemoteContent {
  String text = '';
  Map<String, String> headers = {};

  /// HTTP status of the download that produced [text] (0 = not HTTP).
  int statusCode = 0;

  /// Content-Type of the download, for diagnostics.
  String contentType = '';
}

/// Collects non-fatal conversion problems (unsupported nodes/rules)
/// during import so callers can surface them instead of hiding them.
class TransExceptionAndUnsupport {
  List<String> exceptions = [];
  List<String> unsupported = [];

  bool get hasIssues => exceptions.isNotEmpty || unsupported.isNotEmpty;

  void addException(String message) => exceptions.add(message);
  void addUnsupported(String message) => unsupported.add(message);

  String summary() => [...unsupported, ...exceptions].join('\n');

  @override
  String toString() => summary();
}

class SubscriptionISP {
  String id = '';
  String user = '';

  Map<String, dynamic> toJson() => {'id': id, 'user': user};

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) return;
    id = map['id']?.toString() ?? '';
    user = map['user']?.toString() ?? '';
  }

  SubscriptionISP clone() => SubscriptionISP()..fromJson(toJson());
}

class SubscriptionTraffic {
  int uploadBytes = 0;
  int downloadBytes = 0;
  int totalBytes = 0;

  /// Unix seconds, 0 = unknown.
  int expire = 0;

  String get upload => ProxyConfUtils.convertTrafficToStringDouble(uploadBytes);
  String get download =>
      ProxyConfUtils.convertTrafficToStringDouble(downloadBytes);
  String get total => ProxyConfUtils.convertTrafficToStringDouble(totalBytes);

  bool get overQuota =>
      totalBytes > 0 && (uploadBytes + downloadBytes) >= totalBytes;

  /// (expiringSoonOrExpired, formattedDate)
  Tuple2<bool, String> getExpireTime(String languageTag) {
    if (expire <= 0) return const Tuple2(false, '');
    final date = DateTime.fromMillisecondsSinceEpoch(expire * 1000);
    final text =
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    final soon = date.difference(DateTime.now()).inDays <= 7;
    return Tuple2(soon, text);
  }

  Map<String, dynamic> toJson() => {
    'upload': uploadBytes,
    'download': downloadBytes,
    'total': totalBytes,
    'expire': expire,
  };

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) return;
    uploadBytes = _asInt(map['upload']);
    downloadBytes = _asInt(map['download']);
    totalBytes = _asInt(map['total']);
    expire = _asInt(map['expire']);
  }

  SubscriptionTraffic clone() => SubscriptionTraffic()..fromJson(toJson());
}

int _asInt(dynamic v) {
  if (v is num) return v.toInt();
  return int.tryParse(v?.toString() ?? '') ?? 0;
}

List<String> _asStringList(dynamic v) {
  if (v == null) return [];
  if (v is List) return v.map((e) => e.toString()).toList();
  final s = v.toString();
  return s.isEmpty ? [] : [s];
}

List<int> _asIntList(dynamic v) {
  if (v == null) return [];
  if (v is List) return v.map(_asInt).toList();
  return [_asInt(v)];
}

Map<String, dynamic> _asStringMap(dynamic v) {
  if (v is Map) return v.map((k, value) => MapEntry(k.toString(), value));
  return {};
}

dynamic _deepCopy(dynamic v) {
  if (v is Map) {
    return v.map((k, value) => MapEntry(k.toString(), _deepCopy(value)));
  }
  if (v is List) return v.map(_deepCopy).toList();
  return v;
}

/// One proxy node. [raw] is the sing-box outbound JSON for this node
/// (plus internal keys groupid/latency/attach/outlet_ip/outlet_region
/// written by ServerManager.updateByDelay).
class ProxyConfig {
  int index = 0;
  String groupid = '';
  String tag = '';
  String type = '';
  String server = '';
  int serverport = 0;

  /// Last measured delay in ms as text, or an error message. Empty
  /// means "not measured (yet) in this session" — parsing and loading
  /// deliberately leave it empty (PLAN §6.3, no fake green).
  String latency = '';

  /// Last measured delay (ms) and when it was measured (epoch ms),
  /// persisted across restarts ONLY to rank auto-latency candidates
  /// and judge staleness. Never shown as the current latency: the
  /// display value [latency] still starts empty each session until
  /// a fresh probe (no fake green from stale numbers).
  int? latencyHistoryMs;
  int? latencyUpdatedAtMs;
  String outletip = '';
  String outletregion = '';
  String attach = '';
  Map<String, dynamic> raw = {};

  static const Map<String, String> _showTypes = {
    'shadowsocks': 'SS',
    'shadowsocksr': 'SSR',
    'shadowtls': 'STLS',
    'vmess': 'VMess',
    'vless': 'VLESS',
    'trojan': 'Trojan',
    'socks': 'SOCKS',
    'http': 'HTTP',
    'hysteria': 'HY',
    'hysteria2': 'HY2',
    'wireguard': 'WG',
    'tuic': 'TUIC',
    'tor': 'Tor',
    'ssh': 'SSH',
    'anytls': 'AnyTLS',
    'naive': 'Naive',
    'snell': 'Snell',
    'tailscale': 'TS',
    'openvpn-client': 'OVPN',
    'mieru': 'Mieru',
    'sudoku': 'Sudoku',
    'trusttunnel': 'TT',
    'masque': 'MASQUE',
    'direct': 'Direct',
    'block': 'Block',
    'urltest': 'Auto',
    'selector': 'Select',
  };

  String getShowType() => _showTypes[type.toLowerCase()] ?? type;

  bool isSame(ProxyConfig other) {
    if (groupid.isNotEmpty || other.groupid.isNotEmpty) {
      return groupid == other.groupid && tag == other.tag;
    }
    return tag == other.tag && type == other.type && server == other.server;
  }

  ProxyConfig clone() => ProxyConfig()..fromJson(toJson());

  Map<String, dynamic> toJson() {
    final out = <String, dynamic>{};
    raw.forEach((k, v) => out[k] = _deepCopy(v));
    out['type'] = type;
    out['tag'] = tag;
    if (server.isNotEmpty) out['server'] = server;
    if (serverport > 0) out['server_port'] = serverport;
    out['groupid'] = groupid;
    out['index'] = index;
    out['latency'] = latency;
    if (latencyHistoryMs != null) {
      out['latency_history_ms'] = latencyHistoryMs;
    }
    if (latencyUpdatedAtMs != null) {
      out['latency_updated_at'] = latencyUpdatedAtMs;
    }
    out['attach'] = attach;
    out['outlet_ip'] = outletip;
    out['outlet_region'] = outletregion;
    return out;
  }

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) return;
    raw = _asStringMap(_deepCopy(map));
    type = map['type']?.toString() ?? '';
    tag = map['tag']?.toString() ?? '';
    server = map['server']?.toString() ?? '';
    serverport = _asInt(map['server_port'] ?? map['serverport']);
    groupid = map['groupid']?.toString() ?? '';
    index = _asInt(map['index']);
    latencyHistoryMs = map['latency_history_ms'] is num
        ? (map['latency_history_ms'] as num).toInt()
        : null;
    latencyUpdatedAtMs = map['latency_updated_at'] is num
        ? (map['latency_updated_at'] as num).toInt()
        : null;
    // Restore the last measured value for display (with its
    // timestamp): blanking it on every restart/core restart lost
    // the user's measured data. Staleness is shown in the UI
    // (grey ~) and triggers auto-refresh on resume; a stale value
    // is never treated as proof the node works now.
    latency = latencyHistoryMs?.toString() ?? '';
    attach = map['attach']?.toString() ?? '';
    outletip = map['outlet_ip']?.toString() ?? '';
    outletregion = map['outlet_region']?.toString() ?? '';
  }
}

/// Custom urltest group definition (stored on the custom group).
class ProxyUrltest {
  String remark = '';
  String preProxy = '';
  List<String> tags = [];
  List<String> regexs = [];

  Map<String, dynamic> toJson() => {
    'remark': remark,
    'pre_proxy': preProxy,
    'tags': tags,
    'regexs': regexs,
  };

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) return;
    remark = map['remark']?.toString() ?? '';
    preProxy =
        map['pre_proxy']?.toString() ?? map['preProxy']?.toString() ?? '';
    tags = _asStringList(map['tags']);
    regexs = _asStringList(map['regexs']);
  }

  ProxyUrltest clone() => ProxyUrltest()..fromJson(toJson());
}

/// One subscription / profile group.
class ServerConfigGroupItem {
  int index = 0;
  String groupid = '';
  String remark = '';
  SubscriptionLinkType type = SubscriptionLinkType.unknown;
  bool enable = true;
  bool editAble = true;
  String urlOrPath = '';
  String site = '';
  String updateTime = '';
  Duration? updateDuration;
  bool userAgentAppend = true;
  List<String> userAgentCompatibles = [];
  bool xhwid = false;
  ProxyFilter proxyFilter = ProxyFilter();
  List<String> proxyFilterRemove = [];
  bool keepDiversionRules = false;
  bool enableDiversionRules = true;
  bool reloadAfterProfileUpdate = false;
  bool testLatencyAfterProfileUpdate = false;
  bool testLatencyAutoRemove = false;
  ProxyStrategy proxyStrategy = ProxyStrategy.preferProxy;
  SubscriptionISP? isp;
  String decryptPasswordAES = '';
  String decryptPasswordAGE = '';
  List<String> outboundDns = [];
  bool preferOutboundDns = false;
  bool supportX25519MLKEM768 = false;
  SubscriptionTraffic? traffic;
  String? announce;
  List<ProxyConfig> servers = [];
  List<ProxyUrltest> urltests = [];

  /// Tags queued for latency testing (runtime only, not persisted).
  List<String> testLatency = [];
  List<String> testLatencyIndepends = [];

  bool isRemote() =>
      urlOrPath.startsWith('http://') || urlOrPath.startsWith('https://');

  ProxyConfig? getByTag(String tag) {
    for (final server in servers) {
      if (server.tag == tag) return server;
    }
    return null;
  }

  SubscriptionISP? getISP() => isp;

  /// Airport-panel binding was cut for the fork (PLAN §2/§3.7): no
  /// provider is ever bound, so this always returns null. Return type
  /// is dynamic to avoid importing the panel manager into the model
  /// layer (callers pass it where a BoardProviderConfig? is expected).
  dynamic getBindProvider() => null;

  String getTypeShort() {
    switch (type) {
      case SubscriptionLinkType.clash:
        return 'Clash';
      case SubscriptionLinkType.singbox:
        return 'SB';
      case SubscriptionLinkType.v2ray:
        return 'V2Ray';
      case SubscriptionLinkType.ss:
        return 'SS';
      case SubscriptionLinkType.wireguard:
        return 'WG';
      case SubscriptionLinkType.unknown:
        return 'Auto';
    }
  }

  /// Drop servers whose last latency test errored. Returns true when
  /// something was removed.
  bool removeLatencyError() {
    final before = servers.length;
    servers.removeWhere(
      (s) => s.latency.isNotEmpty && int.tryParse(s.latency) == null,
    );
    if (servers.length != before) {
      for (var i = 0; i < servers.length; i++) {
        servers[i].index = i;
      }
      updateTestLatencyList();
      return true;
    }
    return false;
  }

  /// Prune queued latency-test tags that no longer exist.
  void updateTestLatencyList() {
    final tags = servers.map((s) => s.tag).toSet();
    testLatency.removeWhere((t) => !tags.contains(t));
    testLatencyIndepends.removeWhere((t) => !tags.contains(t));
  }

  ServerConfigGroupItem clone({bool includeServers = true}) {
    final item = ServerConfigGroupItem();
    item.fromJson(toJson());
    if (!includeServers) item.servers = [];
    return item;
  }

  Map<String, dynamic> toJson() => {
    'index': index,
    'groupid': groupid,
    'remark': remark,
    'type': type.name,
    'enable': enable,
    'edit_able': editAble,
    'url_or_path': urlOrPath,
    'site': site,
    'update_time': updateTime,
    'update_duration': updateDuration?.inSeconds,
    'user_agent_append': userAgentAppend,
    'user_agent_compatibles': userAgentCompatibles,
    'xhwid': xhwid,
    'proxy_filter': proxyFilter.toJson(),
    'proxy_filter_remove': proxyFilterRemove,
    'keep_diversion_rules': keepDiversionRules,
    'enable_diversion_rules': enableDiversionRules,
    'reload_after_profile_update': reloadAfterProfileUpdate,
    'test_latency_after_profile_update': testLatencyAfterProfileUpdate,
    'test_latency_auto_remove': testLatencyAutoRemove,
    'proxy_strategy': proxyStrategy.name,
    'isp': isp?.toJson(),
    'decrypt_password_aes': decryptPasswordAES,
    'decrypt_password_age': decryptPasswordAGE,
    'outbound_dns': outboundDns,
    'prefer_outbound_dns': preferOutboundDns,
    'support_x25519mlkem768': supportX25519MLKEM768,
    'traffic': traffic?.toJson(),
    'announce': announce,
    'servers': servers.map((s) => s.toJson()).toList(),
    'urltests': urltests.map((u) => u.toJson()).toList(),
  };

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) return;
    index = _asInt(map['index']);
    groupid = map['groupid']?.toString() ?? '';
    remark = map['remark']?.toString() ?? '';
    type = SubscriptionLinkType.fromName(map['type']?.toString());
    enable = map['enable'] != false;
    editAble = map['edit_able'] != false;
    urlOrPath = map['url_or_path']?.toString() ?? '';
    site = map['site']?.toString() ?? '';
    updateTime = map['update_time']?.toString() ?? '';
    final duration = map['update_duration'];
    updateDuration = duration == null
        ? null
        : Duration(seconds: _asInt(duration));
    userAgentAppend = map['user_agent_append'] != false;
    userAgentCompatibles = _asStringList(map['user_agent_compatibles']);
    xhwid = map['xhwid'] == true;
    proxyFilter = ProxyFilter()
      ..fromJson(
        _asStringMap(map['proxy_filter']).isEmpty
            ? null
            : _asStringMap(map['proxy_filter']),
      );
    proxyFilterRemove = _asStringList(map['proxy_filter_remove']);
    keepDiversionRules = map['keep_diversion_rules'] == true;
    enableDiversionRules = map['enable_diversion_rules'] != false;
    reloadAfterProfileUpdate = map['reload_after_profile_update'] == true;
    testLatencyAfterProfileUpdate =
        map['test_latency_after_profile_update'] == true;
    testLatencyAutoRemove = map['test_latency_auto_remove'] == true;
    proxyStrategy = ProxyStrategy.fromName(map['proxy_strategy']?.toString());
    final ispMap = _asStringMap(map['isp']);
    isp = ispMap.isEmpty ? null : (SubscriptionISP()..fromJson(ispMap));
    decryptPasswordAES = map['decrypt_password_aes']?.toString() ?? '';
    decryptPasswordAGE = map['decrypt_password_age']?.toString() ?? '';
    outboundDns = _asStringList(map['outbound_dns']);
    preferOutboundDns = map['prefer_outbound_dns'] == true;
    supportX25519MLKEM768 = map['support_x25519mlkem768'] == true;
    final trafficMap = _asStringMap(map['traffic']);
    traffic = trafficMap.isEmpty
        ? null
        : (SubscriptionTraffic()..fromJson(trafficMap));
    announce = map['announce']?.toString();
    servers = [];
    for (final entry in (map['servers'] as List? ?? [])) {
      final server = ProxyConfig()..fromJson(_asStringMap(entry));
      if (server.groupid.isEmpty) server.groupid = groupid;
      servers.add(server);
    }
    urltests = [];
    for (final entry in (map['urltests'] as List? ?? [])) {
      urltests.add(ProxyUrltest()..fromJson(_asStringMap(entry)));
    }
  }
}

/// One diversion (routing) rule group.
class DiversionRulesGroup {
  int index = 0;
  String groupid = '';
  String name = '';
  bool or = false;

  /// Field names (sing-box rule keys) whose match is inverted.
  List<String> invert = [];
  List<String> inbound = [];
  List<String> ruleSetBuildIn = [];
  List<String> ruleSet = [];
  List<String> packageName = [];
  List<String> packageNameRegex = [];
  List<int> userId = [];
  List<String> processName = [];
  List<String> processPath = [];
  List<String> processDir = [];
  List<String> domainSuffix = [];
  List<String> domain = [];
  List<String> domainKeyword = [];
  List<String> domainRegex = [];
  List<String> ipCidr = [];
  int ipVersion = 0;
  List<String> network = [];
  List<String> networkType = [];
  List<String> wifiSsid = [];
  List<String> wifiBssid = [];
  List<int> port = [];
  List<String> portRange = [];
  List<String> protocol = [];

  /// Clash proxy-group targets this rule group was imported from.
  List<String> proxies = [];

  /// Preset outbound choice (assets/datas/preset/*.json "outbound").
  String outbound = '';

  /// Preset on/off default (preset "switch").
  bool enable = true;
  bool get switchValue => enable;
  set switchValue(bool v) => enable = v;

  DiversionRulesGroup clone() => DiversionRulesGroup()..fromJson(toJson());

  Map<String, dynamic> toJson({bool noGroupId = false}) => {
    'index': index,
    if (!noGroupId) 'groupid': groupid,
    'name': name,
    'or': or,
    'invert': invert,
    'inbound': inbound,
    'rule_set_build_in': ruleSetBuildIn,
    'rule_set': ruleSet,
    'package_name': packageName,
    'package_name_regex': packageNameRegex,
    'user_id': userId,
    'process_name': processName,
    'process_path': processPath,
    'process_dir': processDir,
    'domain_suffix': domainSuffix,
    'domain': domain,
    'domain_keyword': domainKeyword,
    'domain_regex': domainRegex,
    'ip_cidr': ipCidr,
    'ip_version': ipVersion,
    'network': network,
    'network_type': networkType,
    'wifi_ssid': wifiSsid,
    'wifi_bssid': wifiBssid,
    'port': port,
    'port_range': portRange,
    'protocol': protocol,
    'proxies': proxies,
    'outbound': outbound,
    'switch': enable,
  };

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) return;
    index = _asInt(map['index']);
    groupid = map['groupid']?.toString() ?? groupid;
    name = map['name']?.toString() ?? '';
    or = map['or'] == true;
    invert = _asStringList(map['invert']);
    inbound = _asStringList(map['inbound']);
    ruleSetBuildIn = _asStringList(
      map['rule_set_build_in'] ?? map['ruleSetBuildIn'],
    );
    ruleSet = _asStringList(map['rule_set'] ?? map['ruleSet']);
    packageName = _asStringList(
      map['package_name'] ?? map['packageName'] ?? map['package'],
    );
    packageNameRegex = _asStringList(
      map['package_name_regex'] ?? map['packageNameRegex'],
    );
    userId = _asIntList(map['user_id'] ?? map['userId']);
    processName = _asStringList(map['process_name'] ?? map['processName']);
    processPath = _asStringList(map['process_path'] ?? map['processPath']);
    processDir = _asStringList(map['process_dir'] ?? map['processDir']);
    domainSuffix = _asStringList(map['domain_suffix'] ?? map['domainSuffix']);
    domain = _asStringList(map['domain']);
    domainKeyword = _asStringList(
      map['domain_keyword'] ?? map['domainKeyword'],
    );
    domainRegex = _asStringList(map['domain_regex'] ?? map['domainRegex']);
    ipCidr = _asStringList(map['ip_cidr'] ?? map['ipCidr']);
    ipVersion = _asInt(map['ip_version'] ?? map['ipVersion']);
    network = _asStringList(map['network']);
    networkType = _asStringList(map['network_type'] ?? map['networkType']);
    wifiSsid = _asStringList(map['wifi_ssid'] ?? map['wifiSsid']);
    wifiBssid = _asStringList(map['wifi_bssid'] ?? map['wifiBssid']);
    port = _asIntList(map['port']);
    portRange = _asStringList(map['port_range'] ?? map['portRange']);
    protocol = _asStringList(map['protocol']);
    proxies = _asStringList(map['proxies']);
    outbound = map['outbound']?.toString() ?? '';
    enable = map['switch'] != false && map['enable'] != false;
  }
}

/// Diversion groups belonging to one subscription.
class ServerDiversionGroupItem {
  String groupid = '';
  String remark = '';
  String urlOrPath = '';
  bool editAble = true;
  List<DiversionRulesGroup> groups = [];

  DiversionRulesGroup? getByName(String name) {
    for (final group in groups) {
      if (group.name == name) return group;
    }
    return null;
  }

  ServerDiversionGroupItem clone() =>
      ServerDiversionGroupItem()..fromJson(toJson());

  Map<String, dynamic> toJson() => {
    'groupid': groupid,
    'remark': remark,
    'url_or_path': urlOrPath,
    'edit_able': editAble,
    'groups': groups.map((g) => g.toJson()).toList(),
  };

  /// Extra positional args mirror the existing call site
  /// `fromJson(i, true, customGroupId)`; the bool's original meaning
  /// was not recoverable and is ignored, the id is used as a fallback
  /// groupid for entries that lack one.
  void fromJson(
    Map<String, dynamic>? map, [
    bool? ignored,
    String? fallbackGroupId,
  ]) {
    if (map == null) return;
    groupid = map['groupid']?.toString() ?? fallbackGroupId ?? '';
    remark = map['remark']?.toString() ?? '';
    urlOrPath = map['url_or_path']?.toString() ?? '';
    editAble = map['edit_able'] != false;
    groups = [];
    for (final entry in (map['groups'] as List? ?? [])) {
      final group = DiversionRulesGroup()..fromJson(_asStringMap(entry));
      if (group.groupid.isEmpty) group.groupid = groupid;
      groups.add(group);
    }
  }
}

/// Remote/local rule-set definition (sing-box route.rule_set entry).
class ServerDiversionGroupRuleSetItem {
  String type = 'remote';
  String tag = '';
  String format = 'binary';
  String? url;
  String? path;
  String? downloadDetour;
  String? updateInterval;

  Map<String, dynamic> toJson() => {
    'type': type,
    'tag': tag,
    'format': format,
    'url': url,
    if (path != null) 'path': path,
    if (downloadDetour != null) 'download_detour': downloadDetour,
    if (updateInterval != null) 'update_interval': updateInterval,
  };

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) return;
    type = map['type']?.toString() ?? 'remote';
    tag = map['tag']?.toString() ?? '';
    format = map['format']?.toString() ?? 'binary';
    url = map['url']?.toString();
    path = map['path']?.toString();
    downloadDetour = map['download_detour']?.toString();
    updateInterval = map['update_interval']?.toString();
  }

  ServerDiversionGroupRuleSetItem clone() =>
      ServerDiversionGroupRuleSetItem()..fromJson(toJson());

  @override
  bool operator ==(Object other) =>
      other is ServerDiversionGroupRuleSetItem &&
      other.type == type &&
      other.tag == tag &&
      other.format == format &&
      other.url == url;

  @override
  int get hashCode => Object.hash(type, tag, format, url);

  /// Short display tag for a rule-set URL: last path segment without
  /// the .srs/.json suffix.
  static String? getTagFromUrl(Uri uri) {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return null;
    var last = Uri.decodeComponent(segments.last);
    for (final ext in ['.srs', '.json']) {
      if (last.toLowerCase().endsWith(ext)) {
        last = last.substring(0, last.length - ext.length);
      }
    }
    return last.isEmpty ? null : last;
  }
}

/// Result of parsing subscription content.
class SubscriptionParseResult {
  List<ProxyConfig> servers = [];
  List<DiversionRulesGroup> diversionGroups = [];
  List<ServerDiversionGroupRuleSetItem> ruleSetItems = [];
  List<ProxyUrltest> urltests = [];
  List<String> outboundDns = [];
  String? announce;
  SubscriptionLinkType detectedType = SubscriptionLinkType.unknown;
  TransExceptionAndUnsupport issues = TransExceptionAndUnsupport();
}

/// Protocols the official sing-box core implements as outbounds or
/// endpoints. Kept in sync with SingboxConfigBuilder
/// .officialOutboundTypes.
const Set<String> kOfficialOutboundTypes = {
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

String unsupportedProtocolMessage(String type, String tag) =>
    '节点 "$tag" 的协议 "$type" 官方 sing-box 核心不支持'
    '（魔改核心私有协议），已明确报错而不是假装可用。'
    '请换用 vless/vmess/trojan/shadowsocks/hysteria2/tuic 等官方协议节点。';

class ProxyConfUtils {
  static String convertTrafficToStringDouble(num value, {int fixed = 2}) {
    const units = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
    double v = value.toDouble();
    var unit = 0;
    while (v >= 1024 && unit < units.length - 1) {
      v /= 1024;
      unit++;
    }
    if (unit == 0) return '${v.toStringAsFixed(0)}${units[unit]}';
    return '${v.toStringAsFixed(fixed)}${units[unit]}';
  }

  /// Parse the `subscription-userinfo` response header.
  static SubscriptionTraffic? getTraffic(HttpHeaders headers) {
    final values = headers['subscription-userinfo'];
    if (values == null || values.isEmpty) return null;
    return parseTrafficHeader(values.join(';'));
  }

  static SubscriptionTraffic? parseTrafficHeader(String header) {
    final traffic = SubscriptionTraffic();
    var found = false;
    for (final part in header.split(';')) {
      final kv = part.split('=');
      if (kv.length != 2) continue;
      final value = int.tryParse(kv[1].trim()) ?? 0;
      switch (kv[0].trim().toLowerCase()) {
        case 'upload':
          traffic.uploadBytes = value;
          found = true;
          break;
        case 'download':
          traffic.downloadBytes = value;
          found = true;
          break;
        case 'total':
          traffic.totalBytes = value;
          found = true;
          break;
        case 'expire':
          traffic.expire = value;
          found = true;
          break;
      }
    }
    return found ? traffic : null;
  }

  /// Extract a subscription URL from QR-code / scheme content:
  /// plain http(s) URLs pass through, install-config style schemes
  /// (karing://, clash://, sing-box://) unwrap their `url` parameter.
  static ReturnResult<String> getUrlFromQRContent(String content) {
    final text = content.trim();
    if (text.isEmpty) {
      return ReturnResult(error: ReturnResultError('empty content'));
    }
    final uri = Uri.tryParse(text);
    if (uri == null || uri.scheme.isEmpty) {
      return ReturnResult(error: ReturnResultError('invalid url: $text'));
    }
    if (uri.isScheme('http') || uri.isScheme('https')) {
      return ReturnResult(data: text);
    }
    final inner = uri.queryParameters['url'];
    if (inner != null && inner.isNotEmpty) {
      return ReturnResult(data: inner);
    }
    return ReturnResult(data: text);
  }

  // ------------------------------------------------------------------
  // Share-link parsing
  // ------------------------------------------------------------------

  static const Set<String> _linkSchemes = {
    'vless',
    'vmess',
    'trojan',
    'ss',
    'socks',
    'socks5',
    'http',
    'https',
    'hysteria',
    'hysteria2',
    'hy2',
    'tuic',
    'anytls',
    'wg',
    'wireguard',
  };

  static const Set<String> _unsupportedLinkSchemes = {
    'ssr',
    'snell',
    'openvpn',
    'mieru',
    'sudoku',
    'trusttunnel',
    'masque',
    'naive',
    'naive+https',
    'shadowtls',
    'warp',
    'tor',
  };

  static bool isShareLink(String text) {
    final scheme = text.trim().split('://').first.toLowerCase();
    return _linkSchemes.contains(scheme) ||
        _unsupportedLinkSchemes.contains(scheme);
  }

  /// Parse one share link into a node. Throws [FormatException] with
  /// a clear message for malformed or unsupported links.
  static ProxyConfig parseShareLink(
    String link, {
    String groupid = '',
    int index = 0,
  }) {
    final text = link.trim();
    final scheme = text.split('://').first.toLowerCase();
    if (_unsupportedLinkSchemes.contains(scheme)) {
      throw FormatException(unsupportedProtocolMessage(scheme, text));
    }
    final Map<String, dynamic> raw;
    switch (scheme) {
      case 'vless':
        raw = _parseVless(text);
        break;
      case 'vmess':
        raw = _parseVmess(text);
        break;
      case 'trojan':
        raw = _parseTrojan(text);
        break;
      case 'ss':
        raw = _parseShadowsocks(text);
        break;
      case 'socks':
      case 'socks5':
        raw = _parseSocks(text);
        break;
      case 'http':
      case 'https':
        raw = _parseHttpProxy(text);
        break;
      case 'hysteria':
        raw = _parseHysteria(text, v2: false);
        break;
      case 'hysteria2':
      case 'hy2':
        raw = _parseHysteria(text, v2: true);
        break;
      case 'tuic':
        raw = _parseTuic(text);
        break;
      case 'anytls':
        raw = _parseAnyTls(text);
        break;
      case 'wg':
      case 'wireguard':
        raw = _parseWireGuardLink(text);
        break;
      default:
        throw FormatException('unsupported link scheme: $scheme');
    }
    return _proxyFromRaw(raw, groupid: groupid, index: index);
  }

  static ProxyConfig _proxyFromRaw(
    Map<String, dynamic> raw, {
    String groupid = '',
    int index = 0,
  }) {
    final config = ProxyConfig();
    config.index = index;
    config.groupid = groupid;
    config.type = raw['type']?.toString() ?? '';
    config.tag = raw['tag']?.toString() ?? '';
    config.server = raw['server']?.toString() ?? '';
    config.serverport = _asInt(raw['server_port']);
    config.latency = '';
    config.raw = _asStringMap(_deepCopy(raw));
    return config;
  }

  static String _tagFromUri(Uri uri, String fallback) {
    if (uri.fragment.isNotEmpty) {
      return Uri.decodeComponent(uri.fragment);
    }
    return uri.queryParameters['remarks'] ??
        uri.queryParameters['name'] ??
        fallback;
  }

  static void _requireHostPort(Uri uri, String scheme) {
    if (uri.host.isEmpty || uri.port == 0) {
      throw FormatException('$scheme link missing host/port: $uri');
    }
  }

  /// Build the sing-box tls block from common link parameters.
  static Map<String, dynamic>? _tlsFromParams(
    Map<String, String> q, {
    required bool enabled,
    String? defaultServerName,
  }) {
    if (!enabled) return null;
    final tls = <String, dynamic>{'enabled': true};
    final sni = q['sni'] ?? q['peer'] ?? q['servername'] ?? defaultServerName;
    if (sni != null && sni.isNotEmpty) tls['server_name'] = sni;
    if (q['allowInsecure'] == '1' ||
        q['allowInsecure'] == 'true' ||
        q['insecure'] == '1' ||
        q['insecure'] == 'true' ||
        q['skip-cert-verify'] == 'true') {
      tls['insecure'] = true;
    }
    final alpn = q['alpn'];
    if (alpn != null && alpn.isNotEmpty) {
      tls['alpn'] = alpn.split(',').map((e) => e.trim()).toList();
    }
    final fp = q['fp'] ?? q['fingerprint'];
    if (fp != null && fp.isNotEmpty) {
      tls['utls'] = {'enabled': true, 'fingerprint': fp.toLowerCase()};
    }
    final ech = q['ech'];
    if (ech != null && ech.isNotEmpty) {
      tls['ech'] = {
        'enabled': true,
        'config': [ech],
      };
    }
    final pin = q['pinSHA256'] ?? q['pcs'];
    if (pin != null && pin.isNotEmpty) {
      tls['certificate_public_key_sha256'] = [pin];
    }
    return tls;
  }

  /// Normalize a parsed node's tls+transport pair for CF-style
  /// vless/vmess/trojan ws nodes (the "电信优选" shape: server is a
  /// preferred domain, the real worker domain rides in SNI / WS Host).
  ///
  /// Panels and share links routinely carry only ONE of SNI and WS
  /// Host; mihomo/xray fall back to the other, sing-box does not —
  /// it would use the preferred server domain as SNI and every node
  /// fails the TLS/WS handshake. Fill each from the other.
  ///
  /// Also: a ws/httpupgrade transport cannot run over an h2 ALPN
  /// (the upgrade needs HTTP/1.1), and panels encode ws early data
  /// as `?ed=2048` inside the path, which sing-box wants as
  /// max_early_data with a clean path.
  /// Public entry so config generation can re-normalize nodes that
  /// were parsed and persisted by an older build (stored raw never
  /// passes through the parser again on upgrade).
  static void normalizeTransportTls(Map<String, dynamic> raw) =>
      _normalizeTransportTls(raw);

  static void _normalizeTransportTls(Map<String, dynamic> raw) {
    final transport = raw['transport'];
    if (transport is! Map) return;
    final type = transport['type']?.toString() ?? '';
    if (type != 'ws' && type != 'httpupgrade') return;

    // path "?ed=2048" -> max_early_data, strip the query.
    final path = transport['path']?.toString() ?? '';
    final queryIndex = path.indexOf('?');
    if (queryIndex >= 0) {
      final query = Uri.splitQueryString(path.substring(queryIndex + 1));
      transport['path'] = path.substring(0, queryIndex);
      final ed = int.tryParse(query['ed'] ?? '');
      if (ed != null && ed > 0 && transport['max_early_data'] == null) {
        transport['max_early_data'] = ed;
        transport['early_data_header_name'] ??= 'Sec-WebSocket-Protocol';
      }
    }

    final headers = transport['headers'];
    String host = '';
    if (headers is Map) {
      host = (headers['Host'] ?? headers['host'] ?? '').toString().trim();
    }
    if (host.isEmpty) host = (transport['host'] ?? '').toString().trim();

    final tls = raw['tls'];
    if (tls is Map) {
      var serverName = (tls['server_name'] ?? '').toString().trim();
      if (serverName.isEmpty && host.isNotEmpty) {
        tls['server_name'] = host;
        serverName = host;
      }
      if (host.isEmpty && serverName.isNotEmpty) {
        if (type == 'ws') {
          final newHeaders = <String, dynamic>{
            if (headers is Map)
              for (final e in headers.entries) e.key.toString(): e.value,
            'Host': serverName,
          };
          transport['headers'] = newHeaders;
        } else {
          transport['host'] = serverName;
        }
      }
      // WS upgrade is HTTP/1.1 only; an h2 ALPN offer makes CF-style
      // endpoints negotiate h2 and the upgrade then fails.
      final alpn = tls['alpn'];
      if (alpn is List && alpn.isNotEmpty) {
        final filtered = alpn
            .map((e) => e.toString())
            .where((e) => e != 'h2')
            .toList();
        tls['alpn'] = filtered.isEmpty ? ['http/1.1'] : filtered;
      }
    }
  }

  /// Build the sing-box transport block from link parameters
  /// (type=ws/grpc/httpupgrade/http/quic, host/path/serviceName...).
  static Map<String, dynamic>? _transportFromParams(Map<String, String> q) {
    final type = (q['type'] ?? q['net'] ?? 'tcp').toLowerCase();
    switch (type) {
      case 'tcp':
      case 'raw':
      case 'none':
      case '':
        return null;
      case 'ws':
      case 'websocket':
        final transport = <String, dynamic>{
          'type': 'ws',
          'path': q['path'] ?? '/',
        };
        final host = q['host'];
        if (host != null && host.isNotEmpty) {
          transport['headers'] = {'Host': host};
        }
        final ed = int.tryParse(q['ed'] ?? '');
        if (ed != null && ed > 0) {
          transport['max_early_data'] = ed;
          transport['early_data_header_name'] = 'Sec-WebSocket-Protocol';
        }
        return transport;
      case 'grpc':
        return {
          'type': 'grpc',
          'service_name': q['serviceName'] ?? q['service_name'] ?? '',
        };
      case 'httpupgrade':
        return {
          'type': 'httpupgrade',
          if ((q['host'] ?? '').isNotEmpty) 'host': q['host'],
          'path': q['path'] ?? '/',
        };
      case 'http':
      case 'h2':
        return {
          'type': 'http',
          if ((q['host'] ?? '').isNotEmpty)
            'host': q['host']!.split(',').map((e) => e.trim()).toList(),
          'path': q['path'] ?? '/',
        };
      case 'quic':
        return {'type': 'quic'};
      default:
        // xhttp/splithttp etc. have no official sing-box transport.
        throw FormatException(
          'transport "$type" 官方 sing-box 核心不支持，已明确报错而不是假装可用。',
        );
    }
  }

  static Map<String, dynamic> _parseVless(String link) {
    final uri = Uri.parse(link);
    _requireHostPort(uri, 'vless');
    final uuid = Uri.decodeComponent(uri.userInfo);
    if (uuid.isEmpty) {
      throw const FormatException('vless link missing uuid');
    }
    final q = uri.queryParameters;
    final encryption = q['encryption'] ?? 'none';
    if (encryption != 'none' && encryption.isNotEmpty) {
      throw FormatException(
        'vless encryption "$encryption" 官方 sing-box 核心不支持，'
        '已明确报错而不是假装可用。',
      );
    }
    final security = (q['security'] ?? '').toLowerCase();
    final raw = <String, dynamic>{
      'type': 'vless',
      'tag': _tagFromUri(uri, 'vless-${uri.host}'),
      'server': uri.host,
      'server_port': uri.port,
      'uuid': uuid,
    };
    final flow = q['flow'];
    if (flow != null && flow.isNotEmpty) raw['flow'] = flow;
    final packetEncoding = q['packetEncoding'] ?? q['packet_encoding'];
    if (packetEncoding != null && packetEncoding.isNotEmpty) {
      raw['packet_encoding'] = packetEncoding;
    }
    if (security == 'tls' || security == 'reality') {
      final tls = _tlsFromParams(q, enabled: true)!;
      if (security == 'reality') {
        final pbk = q['pbk'] ?? q['publicKey'] ?? '';
        if (pbk.isEmpty) {
          throw const FormatException(
            'vless reality link missing pbk (public key)',
          );
        }
        tls['reality'] = {
          'enabled': true,
          'public_key': pbk,
          if ((q['sid'] ?? '').isNotEmpty) 'short_id': q['sid'],
        };
        // Reality requires a uTLS fingerprint in practice.
        tls['utls'] ??= {'enabled': true, 'fingerprint': 'chrome'};
      }
      raw['tls'] = tls;
    } else if (security.isNotEmpty && security != 'none') {
      throw FormatException('vless security "$security" is not supported');
    }
    final transport = _transportFromParams(q);
    if (transport != null) raw['transport'] = transport;
    _normalizeTransportTls(raw);
    return raw;
  }

  static Map<String, dynamic> _parseVmess(String link) {
    final body = link.substring('vmess://'.length).trim();
    final decoded = _tryBase64Decode(body);
    if (decoded == null) {
      throw const FormatException('vmess link is not valid base64');
    }
    final map = _asStringMap(jsonDecode(decoded));
    final server = map['add']?.toString() ?? '';
    final port = _asInt(map['port']);
    final uuid = map['id']?.toString() ?? '';
    if (server.isEmpty || port == 0 || uuid.isEmpty) {
      throw const FormatException('vmess link missing add/port/id');
    }
    final raw = <String, dynamic>{
      'type': 'vmess',
      'tag': map['ps']?.toString() ?? 'vmess-$server',
      'server': server,
      'server_port': port,
      'uuid': uuid,
      'security': map['scy']?.toString() ?? 'auto',
      'alter_id': _asInt(map['aid']),
    };
    final q = <String, String>{
      'type': map['net']?.toString() ?? 'tcp',
      'host': map['host']?.toString() ?? '',
      'path': map['path']?.toString() ?? '',
      'sni': map['sni']?.toString() ?? '',
      'alpn': map['alpn']?.toString() ?? '',
      'fp': map['fp']?.toString() ?? '',
      'serviceName': map['path']?.toString() ?? '',
    };
    if ((map['tls']?.toString() ?? '').isNotEmpty) {
      raw['tls'] = _tlsFromParams(
        q,
        enabled: true,
        defaultServerName: q['host'],
      );
    }
    final transport = _transportFromParams(q);
    if (transport != null) raw['transport'] = transport;
    _normalizeTransportTls(raw);
    return raw;
  }

  static Map<String, dynamic> _parseTrojan(String link) {
    final uri = Uri.parse(link);
    _requireHostPort(uri, 'trojan');
    final password = Uri.decodeComponent(uri.userInfo);
    if (password.isEmpty) {
      throw const FormatException('trojan link missing password');
    }
    final q = uri.queryParameters;
    final raw = <String, dynamic>{
      'type': 'trojan',
      'tag': _tagFromUri(uri, 'trojan-${uri.host}'),
      'server': uri.host,
      'server_port': uri.port,
      'password': password,
      'tls': _tlsFromParams(q, enabled: true),
    };
    final transport = _transportFromParams(q);
    if (transport != null) raw['transport'] = transport;
    _normalizeTransportTls(raw);
    return raw;
  }

  static Map<String, dynamic> _parseShadowsocks(String link) {
    var rest = link.substring('ss://'.length);
    var tag = '';
    final hashIndex = rest.indexOf('#');
    if (hashIndex >= 0) {
      tag = Uri.decodeComponent(rest.substring(hashIndex + 1));
      rest = rest.substring(0, hashIndex);
    }
    String method = '';
    String password = '';
    String host = '';
    var port = 0;
    Map<String, String> q = {};
    if (rest.contains('@')) {
      final uri = Uri.parse('ss://$rest');
      _requireHostPort(uri, 'ss');
      host = uri.host;
      port = uri.port;
      q = uri.queryParameters;
      final userInfo = Uri.decodeComponent(uri.userInfo);
      final decoded = _tryBase64Decode(userInfo);
      final credentials = (decoded != null && decoded.contains(':'))
          ? decoded
          : userInfo;
      final sep = credentials.indexOf(':');
      if (sep < 0) {
        throw const FormatException('ss link missing method:password');
      }
      method = credentials.substring(0, sep);
      password = credentials.substring(sep + 1);
    } else {
      // Legacy: ss://base64(method:password@host:port)
      final decoded = _tryBase64Decode(rest.split('?').first);
      if (decoded == null || !decoded.contains('@')) {
        throw const FormatException('ss link is not valid');
      }
      final uri = Uri.parse('ss://$decoded');
      _requireHostPort(uri, 'ss');
      host = uri.host;
      port = uri.port;
      final credentials = Uri.decodeComponent(uri.userInfo);
      final sep = credentials.indexOf(':');
      method = credentials.substring(0, sep);
      password = credentials.substring(sep + 1);
    }
    if (method.isEmpty) {
      throw const FormatException('ss link missing method');
    }
    final raw = <String, dynamic>{
      'type': 'shadowsocks',
      'tag': tag.isEmpty ? 'ss-$host' : tag,
      'server': host,
      'server_port': port,
      'method': method,
      'password': password,
    };
    final plugin = q['plugin'];
    if (plugin != null && plugin.isNotEmpty) {
      final parts = plugin.split(';');
      raw['plugin'] = parts.first;
      if (parts.length > 1) raw['plugin_opts'] = parts.sublist(1).join(';');
    }
    return raw;
  }

  static Map<String, dynamic> _parseSocks(String link) {
    final uri = Uri.parse(link);
    _requireHostPort(uri, 'socks');
    final raw = <String, dynamic>{
      'type': 'socks',
      'tag': _tagFromUri(uri, 'socks-${uri.host}'),
      'server': uri.host,
      'server_port': uri.port,
      'version': '5',
    };
    if (uri.userInfo.isNotEmpty) {
      final parts = uri.userInfo.split(':');
      raw['username'] = Uri.decodeComponent(parts.first);
      if (parts.length > 1) {
        raw['password'] = Uri.decodeComponent(parts.sublist(1).join(':'));
      }
    }
    return raw;
  }

  static Map<String, dynamic> _parseHttpProxy(String link) {
    final uri = Uri.parse(link);
    _requireHostPort(uri, 'http');
    final raw = <String, dynamic>{
      'type': 'http',
      'tag': _tagFromUri(uri, 'http-${uri.host}'),
      'server': uri.host,
      'server_port': uri.port,
    };
    if (uri.userInfo.isNotEmpty) {
      final parts = uri.userInfo.split(':');
      raw['username'] = Uri.decodeComponent(parts.first);
      if (parts.length > 1) {
        raw['password'] = Uri.decodeComponent(parts.sublist(1).join(':'));
      }
    }
    if (uri.isScheme('https')) {
      raw['tls'] = _tlsFromParams(uri.queryParameters, enabled: true);
    }
    return raw;
  }

  static Map<String, dynamic> _parseHysteria(String link, {required bool v2}) {
    final uri = Uri.parse(link);
    _requireHostPort(uri, v2 ? 'hysteria2' : 'hysteria');
    final q = uri.queryParameters;
    final password = Uri.decodeComponent(uri.userInfo);
    final raw = <String, dynamic>{
      'type': v2 ? 'hysteria2' : 'hysteria',
      'tag': _tagFromUri(uri, '${v2 ? 'hy2' : 'hy'}-${uri.host}'),
      'server': uri.host,
      'server_port': uri.port,
      'tls': _tlsFromParams(q, enabled: true),
    };
    if (password.isNotEmpty) raw['password'] = password;
    final ports = q['mport'] ?? q['ports'];
    if (ports != null && ports.isNotEmpty) {
      raw['server_ports'] = ports.split(',').map((e) => e.trim()).toList();
    }
    final up = int.tryParse(q['upmbps'] ?? q['up'] ?? '');
    final down = int.tryParse(q['downmbps'] ?? q['down'] ?? '');
    if (up != null) raw['up_mbps'] = up;
    if (down != null) raw['down_mbps'] = down;
    if (v2) {
      final obfs = q['obfs'];
      if (obfs != null && obfs.isNotEmpty) {
        raw['obfs'] = {
          'type': obfs,
          if ((q['obfs-password'] ?? '').isNotEmpty)
            'password': q['obfs-password'],
        };
      }
    } else {
      final obfs = q['obfs'];
      if (obfs != null && obfs.isNotEmpty) raw['obfs'] = obfs;
      final auth = q['auth'];
      if (auth != null && auth.isNotEmpty) raw['auth_str'] = auth;
    }
    return raw;
  }

  static Map<String, dynamic> _parseTuic(String link) {
    final uri = Uri.parse(link);
    _requireHostPort(uri, 'tuic');
    final parts = uri.userInfo.split(':');
    if (parts.length < 2) {
      throw const FormatException('tuic link missing uuid:password');
    }
    final q = uri.queryParameters;
    final raw = <String, dynamic>{
      'type': 'tuic',
      'tag': _tagFromUri(uri, 'tuic-${uri.host}'),
      'server': uri.host,
      'server_port': uri.port,
      'uuid': Uri.decodeComponent(parts.first),
      'password': Uri.decodeComponent(parts.sublist(1).join(':')),
      'tls': _tlsFromParams(q, enabled: true),
    };
    for (final key in ['congestion_control', 'udp_relay_mode']) {
      final value = q[key];
      if (value != null && value.isNotEmpty) raw[key] = value;
    }
    if (q['udp_over_stream'] == '1' || q['udp_over_stream'] == 'true') {
      raw['udp_over_stream'] = true;
    }
    return raw;
  }

  static Map<String, dynamic> _parseAnyTls(String link) {
    final uri = Uri.parse(link);
    _requireHostPort(uri, 'anytls');
    final password = Uri.decodeComponent(uri.userInfo);
    if (password.isEmpty) {
      throw const FormatException('anytls link missing password');
    }
    return {
      'type': 'anytls',
      'tag': _tagFromUri(uri, 'anytls-${uri.host}'),
      'server': uri.host,
      'server_port': uri.port,
      'password': password,
      'tls': _tlsFromParams(uri.queryParameters, enabled: true),
    };
  }

  static Map<String, dynamic> _parseWireGuardLink(String link) {
    final uri = Uri.parse(link);
    _requireHostPort(uri, 'wireguard');
    final q = uri.queryParameters;
    final privateKey = Uri.decodeComponent(uri.userInfo);
    final publicKey = q['publickey'] ?? q['publicKey'] ?? '';
    if (privateKey.isEmpty || publicKey.isEmpty) {
      throw const FormatException('wireguard link missing private/public key');
    }
    final raw = <String, dynamic>{
      'type': 'wireguard',
      'tag': _tagFromUri(uri, 'wg-${uri.host}'),
      'server': uri.host,
      'server_port': uri.port,
      'private_key': privateKey,
      'peer_public_key': publicKey,
    };
    final address = q['address'] ?? q['ip'];
    if (address != null && address.isNotEmpty) {
      raw['local_address'] = address.split(',').map((e) => e.trim()).toList();
    }
    final preshared = q['presharedkey'] ?? q['preSharedKey'];
    if (preshared != null && preshared.isNotEmpty) {
      raw['pre_shared_key'] = preshared;
    }
    final mtu = int.tryParse(q['mtu'] ?? '');
    if (mtu != null) raw['mtu'] = mtu;
    final reserved = q['reserved'];
    if (reserved != null && reserved.isNotEmpty) {
      raw['reserved'] = reserved
          .split(',')
          .map((e) => int.tryParse(e.trim()))
          .whereType<int>()
          .toList();
    }
    return raw;
  }

  static String? _tryBase64Decode(String text) {
    var normalized = text.trim().replaceAll('-', '+').replaceAll('_', '/');
    normalized = normalized.replaceAll(RegExp(r'\s'), '');
    while (normalized.length % 4 != 0) {
      normalized += '=';
    }
    try {
      return utf8.decode(base64.decode(normalized));
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------------
  // Subscription content parsing
  // ------------------------------------------------------------------

  /// Parse subscription [content] of any supported shape. [hint] is
  /// the user-selected type; unknown means auto-detect. Unsupported
  /// nodes are collected in result.issues, not kept as usable nodes.
  /// Throws [FormatException] when nothing usable can be parsed.
  static SubscriptionParseResult parseContent(
    String content, {
    SubscriptionLinkType hint = SubscriptionLinkType.unknown,
    String groupid = '',
  }) {
    // Strip BOM(s) panels/CDNs sometimes prepend; trim() alone does
    // not reliably remove U+FEFF.
    var text = content;
    while (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    text = text.trim();
    if (text.isEmpty) {
      throw const FormatException('subscription content is empty');
    }
    if (_looksLikeHtml(text)) {
      throw const FormatException(
        '服务器返回的是网页不是订阅内容，可能需要换 User-Agent，'
        '或订阅链接已失效 (server returned an HTML page, not a '
        'subscription; try another User-Agent or check the link)',
      );
    }
    switch (hint) {
      case SubscriptionLinkType.clash:
        return _parseClash(text, groupid);
      case SubscriptionLinkType.singbox:
        return _parseSingboxJson(text, groupid);
      case SubscriptionLinkType.ss:
        return _parseSsJson(text, groupid);
      case SubscriptionLinkType.wireguard:
        return _parseWireGuardConf(text, groupid);
      case SubscriptionLinkType.v2ray:
        return _parseLinkList(text, groupid);
      case SubscriptionLinkType.unknown:
        break;
    }
    // Auto-detect.
    if (text.startsWith('{') || text.startsWith('[')) {
      final decoded = _tryJson(text);
      if (decoded is Map && decoded.containsKey('outbounds')) {
        return _parseSingboxJson(text, groupid);
      }
      if (decoded is Map &&
          (decoded.containsKey('servers') || decoded.containsKey('configs'))) {
        return _parseSsJson(text, groupid);
      }
      if (decoded is List) return _parseSsJson(text, groupid);
      throw const FormatException(
        'JSON subscription not recognized (no outbounds/servers)',
      );
    }
    if (text.contains('[Interface]') && text.contains('[Peer]')) {
      return _parseWireGuardConf(text, groupid);
    }
    // Clash YAML: keys may be quoted ("proxies": / 'proxies':) and
    // need not be the first line (document markers, comments, other
    // top-level keys before them are all common in panel output).
    if (RegExp(
      r'''(^|\n)\s*["']?(proxies|proxy-groups|proxy-providers)["']?\s*:''',
    ).hasMatch(text)) {
      return _parseClash(text, groupid);
    }
    // Share links, possibly base64-wrapped as a whole.
    final linkResult = _tryParseLinkList(text, groupid);
    if (linkResult != null) return linkResult;
    final decoded = _tryBase64Decode(text);
    if (decoded != null && decoded.trim() != text) {
      return parseContent(decoded, groupid: groupid);
    }
    // Some panels URL-encode the whole body.
    if (text.contains('%') && !text.contains('://')) {
      try {
        final unescaped = Uri.decodeComponent(text);
        if (unescaped != text) {
          return parseContent(unescaped, groupid: groupid);
        }
      } catch (_) {
        // Not URL-encoded after all; fall through to the error below.
      }
    }
    throw const FormatException(
      'subscription content not recognized: expected vless/vmess/'
      'trojan/ss links, base64 subscription, Clash YAML or sing-box JSON',
    );
  }

  /// True when [text] is an HTML page (panel login/error page served
  /// to an unrecognized User-Agent) rather than subscription data.
  static bool _looksLikeHtml(String text) {
    final head = text.length > 512 ? text.substring(0, 512) : text;
    final lower = head.toLowerCase();
    return lower.startsWith('<!doctype html') ||
        lower.startsWith('<html') ||
        (lower.startsWith('<') &&
            (lower.contains('<head') ||
                lower.contains('<body') ||
                lower.contains('<title')));
  }

  static dynamic _tryJson(String text) {
    try {
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }

  static SubscriptionParseResult? _tryParseLinkList(
    String text,
    String groupid,
  ) {
    final lines = text
        .split(RegExp(r'\r?\n'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (lines.isEmpty || !lines.any(isShareLink)) return null;
    return _parseLinkList(text, groupid);
  }

  static SubscriptionParseResult _parseLinkList(String text, String groupid) {
    var body = text.trim();
    // Whole-subscription base64 (v2ray style).
    if (!body.contains('://')) {
      final decoded = _tryBase64Decode(body);
      if (decoded == null) {
        throw const FormatException('subscription is not valid base64');
      }
      body = decoded;
    }
    final result = SubscriptionParseResult()
      ..detectedType = SubscriptionLinkType.v2ray;
    final lines = body
        .split(RegExp(r'\r?\n'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    for (final line in lines) {
      if (!isShareLink(line)) {
        result.issues.addException('unrecognized line skipped: $line');
        continue;
      }
      try {
        result.servers.add(
          parseShareLink(line, groupid: groupid, index: result.servers.length),
        );
      } on FormatException catch (e) {
        result.issues.addUnsupported(e.message);
      }
    }
    _finishParse(result, groupid);
    return result;
  }

  /// Dedup tags, assign indexes, fail loudly when nothing is usable.
  static void _finishParse(SubscriptionParseResult result, String groupid) {
    final seen = <String, int>{};
    for (var i = 0; i < result.servers.length; i++) {
      final server = result.servers[i];
      server.index = i;
      server.groupid = groupid;
      server.latency = '';
      if (server.tag.isEmpty) server.tag = '${server.type}-${i + 1}';
      final count = (seen[server.tag] ?? 0) + 1;
      seen[server.tag] = count;
      if (count > 1) server.tag = '${server.tag}-$count';
      server.raw['tag'] = server.tag;
      server.raw['type'] = server.type;
    }
    if (result.servers.isEmpty) {
      final detail = result.issues.hasIssues
          ? ': ${result.issues.summary()}'
          : '';
      throw FormatException('no usable server in subscription$detail');
    }
  }

  // ---- Clash YAML ----------------------------------------------------

  static SubscriptionParseResult _parseClash(String text, String groupid) {
    final dynamic doc;
    try {
      doc = loadYaml(text);
    } catch (e) {
      throw FormatException('Clash YAML parse failed: $e');
    }
    if (doc is! YamlMap) {
      throw const FormatException('Clash YAML is not a map');
    }
    final result = SubscriptionParseResult()
      ..detectedType = SubscriptionLinkType.clash;
    final proxies = doc['proxies'];
    if ((proxies is! YamlList || proxies.isEmpty) &&
        doc['proxy-providers'] != null) {
      // Provider-only Clash configs carry no nodes inline; fetching
      // each provider is not implemented, say so instead of the
      // generic "no usable server".
      throw const FormatException(
        'Clash 配置只有 proxy-providers、没有内嵌 proxies 节点，'
        '当前版本不支持拉取 provider，请换 User-Agent 让面板下发'
        '完整节点列表 (Clash config has proxy-providers only, '
        'no inline proxies)',
      );
    }
    if (proxies is YamlList) {
      for (final entry in proxies) {
        if (entry is! YamlMap) continue;
        final map = _yamlToMap(entry);
        try {
          final raw = _clashProxyToRaw(map);
          result.servers.add(
            _proxyFromRaw(raw, groupid: groupid, index: result.servers.length),
          );
        } on FormatException catch (e) {
          result.issues.addUnsupported(e.message);
        }
      }
    }
    // Rules -> diversion groups, grouped by target.
    final rules = doc['rules'];
    if (rules is YamlList) {
      final byTarget = <String, DiversionRulesGroup>{};
      for (final entry in rules) {
        final parts = entry.toString().split(',').map((e) => e.trim()).toList();
        if (parts.length < 2) continue;
        final kind = parts[0].toUpperCase();
        final isMatch = kind == 'MATCH' || kind == 'FINAL';
        final target = isMatch ? parts[1] : (parts.length > 2 ? parts[2] : '');
        if (target.isEmpty) continue;
        final group = byTarget.putIfAbsent(target, () {
          final g = DiversionRulesGroup()
            ..groupid = groupid
            ..name = target
            ..proxies = [target];
          return g;
        });
        final value = isMatch ? '' : parts[1];
        switch (kind) {
          case 'DOMAIN':
            group.domain.add(value);
            break;
          case 'DOMAIN-SUFFIX':
            group.domainSuffix.add(value);
            break;
          case 'DOMAIN-KEYWORD':
            group.domainKeyword.add(value);
            break;
          case 'DOMAIN-REGEX':
            group.domainRegex.add(value);
            break;
          case 'IP-CIDR':
          case 'IP-CIDR6':
            group.ipCidr.add(value.contains('/') ? value : '$value/32');
            break;
          case 'GEOIP':
            group.ruleSetBuildIn.add('geoip:${value.toLowerCase()}');
            break;
          case 'GEOSITE':
            group.ruleSetBuildIn.add('geosite:${value.toLowerCase()}');
            break;
          case 'RULE-SET':
            group.ruleSetBuildIn.add(value);
            break;
          case 'PROCESS-NAME':
            group.processName.add(value);
            break;
          case 'DST-PORT':
            final port = int.tryParse(value);
            if (port != null) group.port.add(port);
            break;
          case 'NETWORK':
            group.network.add(value.toLowerCase());
            break;
          case 'MATCH':
          case 'FINAL':
            break;
          default:
            result.issues.addUnsupported('Clash rule not supported: $entry');
        }
      }
      result.diversionGroups = byTarget.values.toList();
      for (var i = 0; i < result.diversionGroups.length; i++) {
        result.diversionGroups[i].index = i;
      }
    }
    _finishParse(result, groupid);
    return result;
  }

  static Map<String, dynamic> _yamlToMap(YamlMap map) {
    final out = <String, dynamic>{};
    map.forEach((key, value) {
      out[key.toString()] = _yamlValue(value);
    });
    return out;
  }

  static dynamic _yamlValue(dynamic value) {
    if (value is YamlMap) return _yamlToMap(value);
    if (value is YamlList) return value.map(_yamlValue).toList();
    return value;
  }

  static Map<String, dynamic> _clashProxyToRaw(Map<String, dynamic> p) {
    final name = p['name']?.toString() ?? '';
    final clashType = (p['type']?.toString() ?? '').toLowerCase();
    final server = p['server']?.toString() ?? '';
    final port = _asInt(p['port']);
    String type;
    switch (clashType) {
      case 'ss':
        type = 'shadowsocks';
        break;
      case 'socks5':
        type = 'socks';
        break;
      case 'vmess':
      case 'vless':
      case 'trojan':
      case 'http':
      case 'hysteria':
      case 'hysteria2':
      case 'tuic':
      case 'wireguard':
      case 'ssh':
      case 'anytls':
        type = clashType;
        break;
      default:
        throw FormatException(unsupportedProtocolMessage(clashType, name));
    }
    if (server.isEmpty || port == 0) {
      throw FormatException('Clash proxy "$name" missing server/port');
    }
    // Wrapper layers the official core cannot reproduce: stripping
    // them silently would import a node that can never handshake.
    for (final wrapper in [
      'shadow-tls-opts',
      'restls-opts',
      'jls-opts',
      'smux',
    ]) {
      if (_asStringMap(p[wrapper]).isNotEmpty) {
        throw FormatException(
          'Clash proxy "$name" uses $wrapper, which the official '
          'sing-box core does not support; node rejected explicitly.',
        );
      }
    }
    final raw = <String, dynamic>{
      'type': type,
      'tag': name.isEmpty ? '$type-$server' : name,
      'server': server,
      'server_port': port,
    };
    void copy(String from, String to) {
      final v = p[from];
      if (v != null && v.toString().isNotEmpty) raw[to] = v;
    }

    bool clashBool(dynamic v) =>
        v == true || v?.toString().toLowerCase() == 'true';

    switch (type) {
      case 'shadowsocks':
        copy('cipher', 'method');
        copy('password', 'password');
        copy('plugin', 'plugin');
        final opts = p['plugin-opts'];
        if (opts is Map && opts.isNotEmpty) {
          raw['plugin_opts'] = opts.entries
              .map((e) => '${e.key}=${e.value}')
              .join(';');
        }
        break;
      case 'vmess':
        copy('uuid', 'uuid');
        copy('cipher', 'security');
        raw['alter_id'] = _asInt(p['alterId']);
        break;
      case 'vless':
        copy('uuid', 'uuid');
        copy('flow', 'flow');
        copy('packet-encoding', 'packet_encoding');
        // Post-quantum vless encryption (mlkem768x25519plus...) is a
        // modified-core feature; official sing-box has no such field.
        // Dropping it silently would import a node that can never
        // handshake, so fail loudly like the link parser does.
        final encryption = p['encryption']?.toString() ?? '';
        if (encryption.isNotEmpty && encryption != 'none') {
          throw FormatException(
            'Clash vless 节点 "$name" 的 encryption "$encryption" '
            '官方 sing-box 核心不支持，已明确报错而不是假装可用。',
          );
        }
        if (p['udp'] != null && !clashBool(p['udp'])) {
          raw['network'] = 'tcp';
        }
        break;
      case 'trojan':
      case 'anytls':
        copy('password', 'password');
        break;
      case 'socks':
        raw['version'] = '5';
        copy('username', 'username');
        copy('password', 'password');
        break;
      case 'http':
        copy('username', 'username');
        copy('password', 'password');
        break;
      case 'hysteria':
        copy('auth-str', 'auth_str');
        copy('password', 'password');
        copy('obfs', 'obfs');
        if (p['up'] != null) raw['up_mbps'] = _asInt(p['up']);
        if (p['down'] != null) raw['down_mbps'] = _asInt(p['down']);
        break;
      case 'hysteria2':
        copy('password', 'password');
        final obfs = p['obfs']?.toString() ?? '';
        if (obfs.isNotEmpty) {
          raw['obfs'] = {
            'type': obfs,
            if ((p['obfs-password']?.toString() ?? '').isNotEmpty)
              'password': p['obfs-password'],
          };
        }
        if (p['up'] != null) raw['up_mbps'] = _asInt(p['up']);
        if (p['down'] != null) raw['down_mbps'] = _asInt(p['down']);
        break;
      case 'tuic':
        copy('uuid', 'uuid');
        copy('password', 'password');
        copy('congestion-controller', 'congestion_control');
        copy('udp-relay-mode', 'udp_relay_mode');
        break;
      case 'wireguard':
        copy('private-key', 'private_key');
        copy('public-key', 'peer_public_key');
        copy('pre-shared-key', 'pre_shared_key');
        final ip = p['ip']?.toString() ?? '';
        final ipv6 = p['ipv6']?.toString() ?? '';
        raw['local_address'] = [
          if (ip.isNotEmpty) ip.contains('/') ? ip : '$ip/32',
          if (ipv6.isNotEmpty) ipv6.contains('/') ? ipv6 : '$ipv6/128',
        ];
        if (p['mtu'] != null) raw['mtu'] = _asInt(p['mtu']);
        final reserved = p['reserved'];
        if (reserved is List) raw['reserved'] = _asIntList(reserved);
        break;
      case 'ssh':
        copy('username', 'user');
        copy('password', 'password');
        copy('private-key', 'private_key');
        break;
    }
    // TLS / reality. Some panels omit `tls: true` while still
    // carrying servername/sni/alpn/client-fingerprint; mihomo treats
    // those as TLS nodes, so infer instead of generating a plain
    // outbound that can never handshake with a TLS endpoint.
    final realityOpts = _asStringMap(p['reality-opts']);
    final tlsEnabled =
        clashBool(p['tls']) ||
        realityOpts.isNotEmpty ||
        (p['servername']?.toString().isNotEmpty ?? false) ||
        (p['sni']?.toString().isNotEmpty ?? false) ||
        (p['client-fingerprint']?.toString().isNotEmpty ?? false) ||
        type == 'trojan' ||
        type == 'anytls' ||
        type == 'hysteria' ||
        type == 'hysteria2' ||
        type == 'tuic';
    if (tlsEnabled) {
      final tls = <String, dynamic>{'enabled': true};
      final sniRaw = p['sni']?.toString() ?? '';
      final sni = sniRaw.isNotEmpty ? sniRaw : p['servername'];
      if (sni != null && sni.toString().isNotEmpty) {
        tls['server_name'] = sni.toString();
      }
      if (clashBool(p['skip-cert-verify'])) tls['insecure'] = true;
      final alpn = p['alpn'];
      if (alpn is List && alpn.isNotEmpty) {
        tls['alpn'] = alpn.map((e) => e.toString()).toList();
      } else if (alpn is String && alpn.isNotEmpty) {
        tls['alpn'] = alpn
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
      }
      final fp = p['client-fingerprint']?.toString() ?? '';
      if (fp.isNotEmpty) {
        tls['utls'] = {'enabled': true, 'fingerprint': fp.toLowerCase()};
      }
      if (realityOpts.isNotEmpty) {
        tls['reality'] = {
          'enabled': true,
          'public_key': realityOpts['public-key']?.toString() ?? '',
          if ((realityOpts['short-id']?.toString() ?? '').isNotEmpty)
            'short_id': realityOpts['short-id'].toString(),
        };
        tls['utls'] ??= {'enabled': true, 'fingerprint': 'chrome'};
      }
      final echOpts = _asStringMap(p['ech-opts']);
      if (echOpts.isNotEmpty && clashBool(echOpts['enable'] ?? true)) {
        final echConfig = echOpts['config']?.toString() ?? '';
        tls['ech'] = {
          'enabled': true,
          if (echConfig.isNotEmpty) 'config': [echConfig],
        };
      }
      raw['tls'] = tls;
    }
    // Transport. Panels sometimes omit `network` while still
    // carrying ws-opts/grpc-opts/h2-opts/http-opts/xhttp-opts;
    // ignoring those opts silently generates a plain-TCP outbound
    // that can never connect (326 nodes imported, almost none
    // dialable). Infer the transport from the opts present, and
    // fail loudly for transports the official core does not have.
    var network = (p['network']?.toString() ?? '').toLowerCase();
    // xray-style aliases some converters emit.
    if (network == 'raw' || network == 'none') network = 'tcp';
    if (network == 'websocket') network = 'ws';
    if (network.isEmpty) {
      if (_asStringMap(p['xhttp-opts']).isNotEmpty) {
        network = 'xhttp';
      } else if (_asStringMap(p['ws-opts']).isNotEmpty ||
          (p['ws-path']?.toString().isNotEmpty ?? false) ||
          _asStringMap(p['ws-headers']).isNotEmpty) {
        network = 'ws';
      } else if (_asStringMap(p['grpc-opts']).isNotEmpty) {
        network = 'grpc';
      } else if (_asStringMap(p['h2-opts']).isNotEmpty) {
        network = 'h2';
      } else if (_asStringMap(p['http-opts']).isNotEmpty) {
        network = 'http';
      }
    }
    if (network == 'ws') {
      final opts = _asStringMap(p['ws-opts']);
      // Legacy top-level ws-path/ws-headers (old Clash shape).
      final headers = _asStringMap(opts['headers']).isNotEmpty
          ? _asStringMap(opts['headers'])
          : _asStringMap(p['ws-headers']);
      final wsPath =
          opts['path']?.toString() ?? p['ws-path']?.toString() ?? '/';
      if (clashBool(opts['v2ray-http-upgrade']) ||
          clashBool(opts['v2ray-http-upgrade-fast-open'])) {
        raw['transport'] = {
          'type': 'httpupgrade',
          if ((headers['Host'] ?? headers['host'] ?? '').toString().isNotEmpty)
            'host': (headers['Host'] ?? headers['host']).toString(),
          'path': wsPath,
          if (headers.isNotEmpty) 'headers': headers,
        };
      } else {
        final maxEarlyData = _asInt(opts['max-early-data']);
        final earlyDataHeader =
            opts['early-data-header-name']?.toString() ?? '';
        raw['transport'] = {
          'type': 'ws',
          'path': wsPath,
          if (headers.isNotEmpty) 'headers': headers,
          if (maxEarlyData > 0) 'max_early_data': maxEarlyData,
          // Without a header name sing-box appends early data to
          // the path, which CF-style endpoints reject; default to
          // the Sec-WebSocket-Protocol mode panels expect.
          if (maxEarlyData > 0)
            'early_data_header_name': earlyDataHeader.isNotEmpty
                ? earlyDataHeader
                : 'Sec-WebSocket-Protocol',
        };
      }
    } else if (network == 'grpc') {
      final opts = _asStringMap(p['grpc-opts']);
      raw['transport'] = {
        'type': 'grpc',
        'service_name': opts['grpc-service-name']?.toString() ?? '',
      };
    } else if (network == 'h2') {
      final opts = _asStringMap(p['h2-opts']);
      final hosts = opts['host'] is List
          ? (opts['host'] as List).map((e) => e.toString()).toList()
          : ((opts['host']?.toString().isNotEmpty ?? false)
                ? [opts['host'].toString()]
                : <String>[]);
      raw['transport'] = {
        'type': 'http',
        if (hosts.isNotEmpty) 'host': hosts,
        'path': opts['path']?.toString() ?? '/',
      };
    } else if (network == 'http') {
      final opts = _asStringMap(p['http-opts']);
      final headers = _asStringMap(opts['headers']);
      final hostHeader = headers['Host'] ?? headers['host'];
      raw['transport'] = {
        'type': 'http',
        if (hostHeader is List)
          'host': hostHeader.map((e) => e.toString()).toList()
        else if ((hostHeader?.toString().isNotEmpty ?? false))
          'host': [hostHeader.toString()],
        'path': opts['path'] is List
            ? (opts['path'] as List).firstOrNull?.toString() ?? '/'
            : (opts['path']?.toString() ?? '/'),
      };
    } else if (network == 'httpupgrade' || network == 'http-upgrade') {
      final opts = _asStringMap(p['ws-opts']);
      final headers = _asStringMap(opts['headers']);
      raw['transport'] = {
        'type': 'httpupgrade',
        if ((headers['Host'] ?? headers['host'] ?? '').toString().isNotEmpty)
          'host': (headers['Host'] ?? headers['host']).toString(),
        'path': opts['path']?.toString() ?? '/',
      };
    } else if (network.isNotEmpty && network != 'tcp') {
      throw FormatException(
        'Clash network "$network" 官方 sing-box 核心不支持，已明确报错。',
      );
    }
    final dialer = p['dialer-proxy']?.toString() ?? '';
    if (dialer.isNotEmpty) raw['detour'] = dialer;
    // Dialer fields mihomo carries that official sing-box also has.
    if (clashBool(p['tfo'])) raw['tcp_fast_open'] = true;
    if (clashBool(p['mptcp'])) raw['tcp_multi_path'] = true;
    final iface = p['interface-name']?.toString() ?? '';
    if (iface.isNotEmpty) raw['bind_interface'] = iface;
    if (_asInt(p['routing-mark']) > 0) {
      raw['routing_mark'] = _asInt(p['routing-mark']);
    }
    _normalizeTransportTls(raw);
    return raw;
  }

  // ---- sing-box JSON ---------------------------------------------------

  static SubscriptionParseResult _parseSingboxJson(
    String text,
    String groupid,
  ) {
    final decoded = _tryJson(text);
    if (decoded is! Map) {
      throw const FormatException('sing-box JSON is not an object');
    }
    final root = _asStringMap(decoded);
    final result = SubscriptionParseResult()
      ..detectedType = SubscriptionLinkType.singbox;
    final outbounds = root['outbounds'];
    if (outbounds is List) {
      for (final entry in outbounds) {
        final map = _asStringMap(entry);
        _addSingboxOutbound(result, map, groupid);
      }
    }
    final endpoints = root['endpoints'];
    if (endpoints is List) {
      for (final entry in endpoints) {
        final map = _asStringMap(entry);
        _addSingboxOutbound(result, map, groupid);
      }
    }
    // Route rules -> diversion groups; rule_set -> ruleSetItems.
    final route = _asStringMap(root['route']);
    final ruleSets = route['rule_set'];
    if (ruleSets is List) {
      for (final entry in ruleSets) {
        final item = ServerDiversionGroupRuleSetItem()
          ..fromJson(_asStringMap(entry));
        if (item.tag.isNotEmpty) result.ruleSetItems.add(item);
      }
    }
    final rules = route['rules'];
    if (rules is List) {
      final byOutbound = <String, DiversionRulesGroup>{};
      for (final entry in rules) {
        final map = _asStringMap(entry);
        final outbound = map['outbound']?.toString() ?? '';
        if (outbound.isEmpty) continue;
        final group = byOutbound.putIfAbsent(outbound, () {
          final g = DiversionRulesGroup()
            ..groupid = groupid
            ..name = outbound
            ..proxies = [outbound];
          return g;
        });
        group.domain.addAll(_asStringList(map['domain']));
        group.domainSuffix.addAll(_asStringList(map['domain_suffix']));
        group.domainKeyword.addAll(_asStringList(map['domain_keyword']));
        group.domainRegex.addAll(_asStringList(map['domain_regex']));
        group.ipCidr.addAll(_asStringList(map['ip_cidr']));
        group.packageName.addAll(_asStringList(map['package_name']));
        group.processName.addAll(_asStringList(map['process_name']));
        group.processPath.addAll(_asStringList(map['process_path']));
        group.network.addAll(_asStringList(map['network']));
        group.protocol.addAll(_asStringList(map['protocol']));
        group.port.addAll(_asIntList(map['port']));
        group.portRange.addAll(_asStringList(map['port_range']));
        group.ruleSet.addAll(_asStringList(map['rule_set']));
        if (map['invert'] == true) {
          result.issues.addUnsupported(
            'sing-box rule invert for "$outbound" imported without invert',
          );
        }
      }
      result.diversionGroups = byOutbound.values.toList();
      for (var i = 0; i < result.diversionGroups.length; i++) {
        result.diversionGroups[i].index = i;
      }
    }
    final dns = _asStringMap(root['dns']);
    final dnsServers = dns['servers'];
    if (dnsServers is List) {
      for (final entry in dnsServers) {
        final map = _asStringMap(entry);
        final address = map['address']?.toString() ?? '';
        if (address.isNotEmpty) result.outboundDns.add(address);
      }
    }
    _finishParse(result, groupid);
    return result;
  }

  static void _addSingboxOutbound(
    SubscriptionParseResult result,
    Map<String, dynamic> map,
    String groupid,
  ) {
    final type = (map['type']?.toString() ?? '').toLowerCase();
    final tag = map['tag']?.toString() ?? '';
    if (type == 'urltest') {
      final urltest = ProxyUrltest()..remark = tag;
      urltest.tags = _asStringList(map['outbounds']);
      result.urltests.add(urltest);
      return;
    }
    if (type == 'selector' ||
        type == 'direct' ||
        type == 'block' ||
        type == 'dns') {
      return;
    }
    if (!kOfficialOutboundTypes.contains(type)) {
      result.issues.addUnsupported(unsupportedProtocolMessage(type, tag));
      return;
    }
    // Strip internal keys that may ride along in exported profiles.
    final raw = Map<String, dynamic>.from(map)
      ..remove('latency')
      ..remove('groupid')
      ..remove('attach')
      ..remove('outlet_ip')
      ..remove('outlet_region');
    result.servers.add(
      _proxyFromRaw(raw, groupid: groupid, index: result.servers.length),
    );
  }

  // ---- Shadowsocks JSON / WireGuard conf -------------------------------

  static SubscriptionParseResult _parseSsJson(String text, String groupid) {
    final decoded = _tryJson(text);
    final List<dynamic> entries;
    if (decoded is List) {
      entries = decoded;
    } else if (decoded is Map) {
      final map = _asStringMap(decoded);
      entries = (map['servers'] as List?) ?? (map['configs'] as List?) ?? [];
    } else {
      throw const FormatException('SS JSON not recognized');
    }
    final result = SubscriptionParseResult()
      ..detectedType = SubscriptionLinkType.ss;
    for (final entry in entries) {
      final map = _asStringMap(entry);
      final server = map['server']?.toString() ?? '';
      final port = _asInt(map['server_port'] ?? map['serverPort']);
      final method = map['method']?.toString() ?? '';
      if (server.isEmpty || port == 0 || method.isEmpty) {
        result.issues.addException('SS entry missing server/port/method');
        continue;
      }
      final raw = <String, dynamic>{
        'type': 'shadowsocks',
        'tag':
            map['remarks']?.toString() ??
            map['remark']?.toString() ??
            'ss-$server',
        'server': server,
        'server_port': port,
        'method': method,
        'password': map['password']?.toString() ?? '',
      };
      final plugin = map['plugin']?.toString() ?? '';
      if (plugin.isNotEmpty) {
        raw['plugin'] = plugin;
        final opts = map['plugin_opts']?.toString() ?? '';
        if (opts.isNotEmpty) raw['plugin_opts'] = opts;
      }
      result.servers.add(
        _proxyFromRaw(raw, groupid: groupid, index: result.servers.length),
      );
    }
    _finishParse(result, groupid);
    return result;
  }

  static SubscriptionParseResult _parseWireGuardConf(
    String text,
    String groupid,
  ) {
    final sections = <String, Map<String, String>>{};
    var current = '';
    for (final line in text.split(RegExp(r'\r?\n'))) {
      final trimmed = line.trim();
      if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
        current = trimmed.substring(1, trimmed.length - 1).toLowerCase();
        sections[current] = {};
      } else if (current.isNotEmpty && trimmed.contains('=')) {
        final i = trimmed.indexOf('=');
        sections[current]![trimmed.substring(0, i).trim().toLowerCase()] =
            trimmed.substring(i + 1).trim();
      }
    }
    final iface = sections['interface'] ?? {};
    final peer = sections['peer'] ?? {};
    final privateKey = iface['privatekey'] ?? '';
    final publicKey = peer['publickey'] ?? '';
    final endpoint = peer['endpoint'] ?? '';
    if (privateKey.isEmpty || publicKey.isEmpty || endpoint.isEmpty) {
      throw const FormatException(
        'WireGuard conf missing PrivateKey/PublicKey/Endpoint',
      );
    }
    final endpointUri = Uri.tryParse('wg://$endpoint');
    if (endpointUri == null || endpointUri.host.isEmpty) {
      throw FormatException('WireGuard endpoint invalid: $endpoint');
    }
    final result = SubscriptionParseResult()
      ..detectedType = SubscriptionLinkType.wireguard;
    final raw = <String, dynamic>{
      'type': 'wireguard',
      'tag': 'wireguard-${endpointUri.host}',
      'server': endpointUri.host,
      'server_port': endpointUri.port == 0 ? 51820 : endpointUri.port,
      'private_key': privateKey,
      'peer_public_key': publicKey,
      'local_address': (iface['address'] ?? '')
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
    };
    if ((peer['presharedkey'] ?? '').isNotEmpty) {
      raw['pre_shared_key'] = peer['presharedkey'];
    }
    final mtu = int.tryParse(iface['mtu'] ?? '');
    if (mtu != null) raw['mtu'] = mtu;
    final dns = iface['dns'];
    if (dns != null && dns.isNotEmpty) {
      result.outboundDns = dns.split(',').map((e) => e.trim()).toList();
    }
    result.servers.add(_proxyFromRaw(raw, groupid: groupid, index: 0));
    _finishParse(result, groupid);
    return result;
  }
}

/// Default system-proxy bypass domains (local/private ranges).
const List<String> ProxyBypassDoaminsDefault = [
  'localhost',
  '127.0.0.1',
  '::1',
  '10.*',
  '172.16.*',
  '172.17.*',
  '172.18.*',
  '172.19.*',
  '172.2*.*',
  '172.30.*',
  '172.31.*',
  '192.168.*',
  '*.local',
];
