// Service-group routing + exit selection policy (pure Dart, unit-tested).
//
// Design: ~/workspace/karing-fork/DESIGN-service-groups.md.
// * A service group (Copilot / Gemini / YouTube / ...) gets its own
//   selector outbound `svc-<id>`; route rules for its domains are
//   emitted BEFORE the diversion rules (incl. CN direct), so a
//   service domain can never be judged CN-direct by anycast IP.
// * Empty groups are never generated (no fake green): with no real
//   exit the domains fall through to the normal final outbound.
// * Selection is driven by the app layer (ServiceGroupEngine) from
//   measured latency/bandwidth, not only by the core urltest group:
//   list measurements must actually move the selector.
// * Streaming groups (YouTube / PornHub / Eporner) race ALL exits on
//   sustained bandwidth (4K line: >=25Mbps, <=400ms), sticky while
//   good enough, probes never steal playback bandwidth.
// * Copilot / Gemini: Proton and home exits race in the same top
//   tier (Proton's job is exactly those two services), WARP and
//   subscription exits are the fallback.
import 'dart:math';

enum ExitKind { subscription, warpFree, warpTeam, warpMasque, home, proton }

extension ExitKindName on ExitKind {
  String get key => switch (this) {
    ExitKind.subscription => 'subscription',
    ExitKind.warpFree => 'warp_free',
    ExitKind.warpTeam => 'warp_team',
    ExitKind.warpMasque => 'warp_masque',
    ExitKind.home => 'home',
    ExitKind.proton => 'proton',
  };

  String get label => switch (this) {
    ExitKind.subscription => '订阅',
    ExitKind.warpFree => '免费WARP',
    ExitKind.warpTeam => '团队WARP',
    ExitKind.warpMasque => 'MASQUE',
    ExitKind.home => '家宽',
    ExitKind.proton => 'Proton',
  };

  /// Preference lists use coarse kinds: 'warp' covers free+team WG
  /// and the MASQUE (usque) exit; 'masque' names MASQUE alone.
  bool matchesPreference(String pref) => switch (pref) {
    'warp' =>
      this == ExitKind.warpFree ||
          this == ExitKind.warpTeam ||
          this == ExitKind.warpMasque,
    'masque' => this == ExitKind.warpMasque,
    'home' => this == ExitKind.home,
    'proton' => this == ExitKind.proton,
    'subscription' => this == ExitKind.subscription,
    _ => key == pref,
  };
}

ExitKind? exitKindFromKey(String key) {
  for (final kind in ExitKind.values) {
    if (kind.key == key) return kind;
  }
  return null;
}

/// One exit that can serve a service group.
class ExitCandidate {
  final String tag;
  final ExitKind kind;
  final String label;

  /// Exit region code (JP/US/SG/...), '' = unknown. For subscription
  /// nodes this is name-derived (initial filter only, not verified).
  final String region;
  final bool regionVerified;
  final int? latencyMs;
  final bool available;

  const ExitCandidate({
    required this.tag,
    required this.kind,
    required this.label,
    this.region = '',
    this.regionVerified = false,
    this.latencyMs,
    this.available = true,
  });

  ExitCandidate copyWith({int? latencyMs, bool? available}) => ExitCandidate(
    tag: tag,
    kind: kind,
    label: label,
    region: region,
    regionVerified: regionVerified,
    latencyMs: latencyMs ?? this.latencyMs,
    available: available ?? this.available,
  );

  @override
  String toString() => '$label($tag,${kind.key},$region)';
}

/// User-editable service group definition (persisted in settings).
class ServiceGroup {
  String id;
  String name;
  bool enabled;
  List<String> domains;
  List<String> keywords;

  /// IP CIDR ranges routed to this group (e.g. Telegram DC ranges:
  /// clients connect to raw IPs, domain rules alone miss them).
  List<String> ipCidrs;
  String region;

  /// Coarse exit preference order: home/proton/warp/subscription.
  List<String> exitPreference;

  /// Preference entries in this set race in ONE tier (rank = best of
  /// the set): Copilot/Gemini race Proton vs home head-to-head.
  List<String> raceKinds;

  /// Streaming group: all exits race on sustained bandwidth.
  bool streaming;

  /// Manually chosen exit tag; '' = automatic.
  String manualExitTag;
  bool builtin;

  ServiceGroup({
    required this.id,
    required this.name,
    this.enabled = true,
    List<String>? domains,
    List<String>? keywords,
    List<String>? ipCidrs,
    this.region = '',
    List<String>? exitPreference,
    List<String>? raceKinds,
    this.streaming = false,
    this.manualExitTag = '',
    this.builtin = false,
  }) : domains = domains ?? [],
       keywords = keywords ?? [],
       ipCidrs = ipCidrs ?? [],
       exitPreference =
           exitPreference ?? ['proton', 'home', 'warp', 'subscription'],
       raceKinds = raceKinds ?? [];

  String get selectorTag => 'svc-$id';

  /// Lightweight real-service probe target (same measurement as the
  /// proxy list delay: clash_api delay against this URL).
  String get probeUrl => domains.isEmpty
      ? 'https://www.gstatic.com/generate_204'
      : 'https://${domains.first}/';

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'enabled': enabled,
    'domains': domains,
    'keywords': keywords,
    'ip_cidrs': ipCidrs,
    'region': region,
    'exit_preference': exitPreference,
    'race_kinds': raceKinds,
    'streaming': streaming,
    'manual_exit_tag': manualExitTag,
    'builtin': builtin,
  };

  static ServiceGroup? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id']?.toString() ?? '';
    if (id.isEmpty) return null;
    List<String> strings(Object? v) => v is List
        ? v.map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
        : <String>[];
    return ServiceGroup(
      id: id,
      name: json['name']?.toString() ?? id,
      enabled: json['enabled'] != false,
      domains: strings(json['domains']),
      keywords: strings(json['keywords']),
      ipCidrs: strings(json['ip_cidrs']),
      region: json['region']?.toString() ?? '',
      exitPreference: strings(json['exit_preference']).isEmpty
          ? null
          : strings(json['exit_preference']),
      raceKinds: strings(json['race_kinds']),
      streaming: json['streaming'] == true,
      manualExitTag: json['manual_exit_tag']?.toString() ?? '',
      builtin: json['builtin'] == true,
    );
  }

  ServiceGroup copy() => ServiceGroup.fromJson(toJson())!;
}

/// Default groups injected on first upgrade (user can edit/delete;
/// deleted builtins never resurrect because the settings field then
/// exists). Copilot/Gemini: Proton+home same-tier race, WARP/sub
/// fallback. Streaming trio races everything on bandwidth.
/// Telegram web/media domains (subdomains included via domain_suffix).
const telegramDomains = [
  'telegram.org',
  't.me',
  'telegram.me',
  'telesco.pe',
  'telegram.dog',
  'tdesktop.com',
  'telegra.ph',
  'cdn-telegram.org',
];

/// Telegram DC IP ranges: native clients connect to raw IPs, so
/// domain rules alone do not cover app traffic.
const telegramIpCidrs = [
  '149.154.160.0/20',
  '91.108.4.0/22',
  '91.108.8.0/22',
  '91.108.12.0/22',
  '91.108.16.0/22',
  '91.108.20.0/22',
  '91.108.56.0/22',
  '95.161.64.0/20',
  '185.76.151.0/24',
];

/// Fill a user-created empty "telegram" group with the built-in
/// domains/IP ranges (it previously matched nothing and fell back
/// to auto-select). Only fills when both lists are empty, so user
/// edits are never overwritten. Returns true when filled.
bool fillEmptyTelegramGroup(ServiceGroup group) {
  final isTelegram =
      group.id.toLowerCase() == 'telegram' ||
      group.name.trim().toLowerCase() == 'telegram';
  if (!isTelegram || group.domains.isNotEmpty || group.ipCidrs.isNotEmpty) {
    return false;
  }
  group.domains = [...telegramDomains];
  group.ipCidrs = [...telegramIpCidrs];
  return true;
}

List<ServiceGroup> defaultServiceGroups() => [
  ServiceGroup(
    id: 'copilot',
    name: 'Copilot',
    domains: [
      'copilot.microsoft.com',
      'www.bing.com',
      'bing.com',
      'sydney.bing.com',
      'edgeservices.bing.com',
    ],
    exitPreference: ['proton', 'home', 'warp', 'subscription'],
    raceKinds: ['proton', 'home'],
    builtin: true,
  ),
  ServiceGroup(
    id: 'gemini',
    name: 'Gemini',
    domains: [
      'gemini.google.com',
      'aistudio.google.com',
      'generativelanguage.googleapis.com',
    ],
    region: 'US',
    exitPreference: ['proton', 'home', 'warp', 'subscription'],
    raceKinds: ['proton', 'home'],
    builtin: true,
  ),
  ServiceGroup(
    id: 'chatgpt',
    name: 'ChatGPT',
    domains: [
      'chatgpt.com',
      'chat.openai.com',
      'auth.openai.com',
      'api.openai.com',
      'oaistatic.com',
      'oaiusercontent.com',
    ],
    region: 'US',
    exitPreference: ['warp', 'proton', 'subscription', 'home'],
    builtin: true,
  ),
  ServiceGroup(
    id: 'youtube',
    name: 'YouTube',
    domains: [
      'youtube.com',
      'youtu.be',
      'googlevideo.com',
      'ytimg.com',
      'youtube-nocookie.com',
      'youtubei.googleapis.com',
    ],
    streaming: true,
    builtin: true,
  ),
  ServiceGroup(
    id: 'mewatch',
    name: 'mewatch',
    domains: ['mewatch.sg'],
    region: 'SG',
    exitPreference: ['warp', 'proton', 'home', 'subscription'],
    builtin: true,
  ),
  ServiceGroup(
    id: 'pornhub',
    name: 'PornHub',
    domains: ['cn.pornhub.com', 'pornhub.com', 'phncdn.com'],
    streaming: true,
    builtin: true,
  ),
  ServiceGroup(
    id: 'telegram',
    name: 'Telegram',
    domains: telegramDomains,
    ipCidrs: telegramIpCidrs,
    exitPreference: ['warp', 'subscription', 'proton', 'home'],
    builtin: true,
  ),
  ServiceGroup(
    id: 'eporner',
    name: 'Eporner',
    domains: ['eporner.com', 'eporner.net'],
    streaming: true,
    builtin: true,
  ),
];

/// Region from a subscription node name: flag emoji, Chinese names,
/// English names/cities, bare codes with word boundaries. '' when
/// unknown (never guessed: a wrong region is worse than none).
String detectRegionFromName(String name) {
  // Flag emoji: pair of regional indicators.
  final runes = name.runes.toList();
  for (var i = 0; i + 1 < runes.length; i++) {
    final a = runes[i], b = runes[i + 1];
    if (a >= 0x1F1E6 && a <= 0x1F1FF && b >= 0x1F1E6 && b <= 0x1F1FF) {
      return String.fromCharCodes([a - 0x1F1E6 + 0x41, b - 0x1F1E6 + 0x41]);
    }
  }
  const chinese = {
    '日本': 'JP',
    '东京': 'JP',
    '大阪': 'JP',
    '美国': 'US',
    '洛杉矶': 'US',
    '硅谷': 'US',
    '西雅图': 'US',
    '纽约': 'US',
    '新加坡': 'SG',
    '狮城': 'SG',
    '台湾': 'TW',
    '台北': 'TW',
    '韩国': 'KR',
    '首尔': 'KR',
    '香港': 'HK',
    '英国': 'GB',
    '伦敦': 'GB',
    '德国': 'DE',
    '法兰克福': 'DE',
    '荷兰': 'NL',
    '阿姆斯特丹': 'NL',
    '法国': 'FR',
    '巴黎': 'FR',
    '加拿大': 'CA',
    '澳大利亚': 'AU',
    '悉尼': 'AU',
    '印度': 'IN',
    '泰国': 'TH',
    '曼谷': 'TH',
    '越南': 'VN',
    '马来西亚': 'MY',
    '吉隆坡': 'MY',
    '菲律宾': 'PH',
    '印度尼西亚': 'ID',
    '雅加达': 'ID',
    '中国': 'CN',
    '大陆': 'CN',
  };
  for (final entry in chinese.entries) {
    if (name.contains(entry.key)) return entry.value;
  }
  const words = {
    'japan': 'JP',
    'tokyo': 'JP',
    'osaka': 'JP',
    'america': 'US',
    'usa': 'US',
    'united states': 'US',
    'los angeles': 'US',
    'san jose': 'US',
    'seattle': 'US',
    'singapore': 'SG',
    'taiwan': 'TW',
    'taipei': 'TW',
    'korea': 'KR',
    'seoul': 'KR',
    'hong kong': 'HK',
    'hongkong': 'HK',
    'united kingdom': 'GB',
    'london': 'GB',
    'germany': 'DE',
    'frankfurt': 'DE',
    'netherlands': 'NL',
    'amsterdam': 'NL',
    'france': 'FR',
    'paris': 'FR',
    'canada': 'CA',
    'australia': 'AU',
    'sydney': 'AU',
    'india': 'IN',
    'thailand': 'TH',
    'bangkok': 'TH',
    'vietnam': 'VN',
    'malaysia': 'MY',
    'philippines': 'PH',
    'indonesia': 'ID',
  };
  final lower = name.toLowerCase();
  for (final entry in words.entries) {
    if (RegExp('\\b${RegExp.escape(entry.key)}\\b').hasMatch(lower)) {
      return entry.value;
    }
  }
  // Bare codes: JP-01, [US], SG1 handled via boundaries around the
  // code; "AU" inside a longer word must not match.
  const codes = [
    'JP',
    'US',
    'SG',
    'TW',
    'KR',
    'HK',
    'GB',
    'DE',
    'NL',
    'FR',
    'CA',
    'AU',
    'IN',
    'TH',
    'VN',
    'MY',
    'PH',
    'ID',
    'CN',
  ];
  for (final code in codes) {
    if (RegExp(
      '(^|[^A-Za-z])$code([^A-Za-z]|\$)',
      caseSensitive: false,
    ).hasMatch(name)) {
      return code;
    }
  }
  return '';
}

/// One planned group: selector + rules + honest status notes.
class ServicePlanGroup {
  final ServiceGroup group;
  final List<ExitCandidate> members; // real exits, best first
  final String defaultTag;
  final bool regionRelaxed;

  /// Preferred kinds with no exit present (e.g. Proton/home not
  /// imported yet) — shown in UI instead of pretending.
  final List<String> missingPreferred;

  const ServicePlanGroup({
    required this.group,
    required this.members,
    required this.defaultTag,
    required this.regionRelaxed,
    required this.missingPreferred,
  });

  String get selectorTag => group.selectorTag;

  Map<String, dynamic> selectorJson(String urltestTag) => {
    'type': 'selector',
    'tag': selectorTag,
    'outbounds': [...members.map((m) => m.tag), urltestTag],
    'default': defaultTag,
  };

  List<Map<String, dynamic>> rulesJson() => [
    if (group.domains.isNotEmpty)
      {'domain_suffix': group.domains, 'outbound': selectorTag},
    if (group.keywords.isNotEmpty)
      {'domain_keyword': group.keywords, 'outbound': selectorTag},
    if (group.ipCidrs.isNotEmpty)
      {'ip_cidr': group.ipCidrs, 'outbound': selectorTag},
  ];
}

class ServicePlan {
  final List<ServicePlanGroup> groups;

  /// Enabled groups that produced no selector (no real exit), with
  /// the reason for the status card.
  final Map<String, String> skipped;
  final List<String> warnings;

  const ServicePlan(this.groups, this.skipped, this.warnings);

  ServicePlanGroup? byId(String id) {
    for (final g in groups) {
      if (g.group.id == id) return g;
    }
    return null;
  }
}

const int kServiceGroupMemberCap = 120;

/// Pure planner: group definitions + exit pool -> selectors/rules.
ServicePlan planServiceGroups(
  List<ServiceGroup> groups,
  List<ExitCandidate> exits, {
  String urltestTag = 'urltest',
}) {
  final planned = <ServicePlanGroup>[];
  final skipped = <String, String>{};
  final warnings = <String>[];
  final available = exits.where((e) => e.available).toList();

  int preferenceRank(ServiceGroup group, ExitKind kind) {
    if (group.streaming) return 0; // all exits race
    var rank = group.exitPreference.length;
    for (var i = 0; i < group.exitPreference.length; i++) {
      if (kind.matchesPreference(group.exitPreference[i])) {
        rank = i;
        break;
      }
    }
    // Same-tier race: Proton/home share the best rank of the set.
    if (group.raceKinds.isNotEmpty &&
        group.raceKinds.any((p) => kind.matchesPreference(p))) {
      var best = rank;
      for (var i = 0; i < group.exitPreference.length; i++) {
        if (group.raceKinds.contains(group.exitPreference[i])) {
          best = min(best, i);
        }
      }
      rank = best;
    }
    return rank;
  }

  for (final group in groups) {
    if (!group.enabled) continue;
    if (group.domains.isEmpty && group.keywords.isEmpty && group.ipCidrs.isEmpty) {
      skipped[group.id] = '未配置域名，已回退自动选择';
      continue;
    }
    var pool = available;
    var regionRelaxed = false;
    if (group.region.isNotEmpty) {
      final inRegion = pool
          .where(
            (e) =>
                e.region == group.region ||
                // Special exits with unknown region (WARP anycast)
                // may serve; subscription unknowns may not (name
                // region is only an initial filter).
                (e.region.isEmpty && e.kind != ExitKind.subscription) ||
                // Race-tier exits (Proton/home for Copilot/Gemini)
                // are the user's chosen answer for this service;
                // a group region must not filter them out.
                group.raceKinds.any((p) => e.kind.matchesPreference(p)),
          )
          .toList();
      if (inRegion.isNotEmpty) {
        pool = inRegion;
      } else {
        regionRelaxed = true;
      }
    }
    if (pool.isEmpty) {
      skipped[group.id] = '无可用出口，已回退自动选择';
      continue;
    }
    final sorted = [...pool]
      ..sort((a, b) {
        final byRank = preferenceRank(
          group,
          a.kind,
        ).compareTo(preferenceRank(group, b.kind));
        if (byRank != 0) return byRank;
        // Anti-regression: an UNMEASURED MASQUE exit never squats
        // as a group's default pick. It joins the race and earns
        // the slot with measured latency/bandwidth; until then the
        // previously-fast path (subscription / measured exits)
        // stays in front within the same preference tier.
        final aUnmeasuredMasque =
            a.kind == ExitKind.warpMasque && a.latencyMs == null;
        final bUnmeasuredMasque =
            b.kind == ExitKind.warpMasque && b.latencyMs == null;
        if (aUnmeasuredMasque != bUnmeasuredMasque) {
          return aUnmeasuredMasque ? 1 : -1;
        }
        final la = a.latencyMs ?? 1 << 30;
        final lb = b.latencyMs ?? 1 << 30;
        if (la != lb) return la.compareTo(lb);
        return a.label.compareTo(b.label);
      });
    // Cap subscription members (config size / probe sanity); special
    // exits (Proton/home/WARP) always stay.
    final members = <ExitCandidate>[];
    var subCount = 0;
    for (final exit in sorted) {
      if (exit.kind == ExitKind.subscription) {
        if (subCount >= kServiceGroupMemberCap) continue;
        subCount++;
      }
      members.add(exit);
    }
    final missing = <String>[];
    if (!group.streaming) {
      for (final pref in group.exitPreference.take(2)) {
        if (!available.any((e) => e.kind.matchesPreference(pref))) {
          missing.add(pref);
        }
      }
    }
    final manual = members.where((m) => m.tag == group.manualExitTag);
    final defaultTag = manual.isNotEmpty
        ? manual.first.tag
        : (members.isEmpty ? urltestTag : members.first.tag);
    planned.add(
      ServicePlanGroup(
        group: group,
        members: members,
        defaultTag: defaultTag,
        regionRelaxed: regionRelaxed,
        missingPreferred: missing,
      ),
    );
  }
  return ServicePlan(planned, skipped, warnings);
}

/// urltest group members: candidate subset (<=40), never all nodes.
/// Current + fastest known + one representative per region + a few
/// unmeasured, so the core probe round can actually finish.
List<String> pickUrltestMembers(
  List<ExitCandidate> exits, {
  String currentTag = '',
  int cap = 40,
}) {
  final subs = exits
      .where((e) => e.available && e.kind == ExitKind.subscription)
      .toList();
  final result = <String>[];
  void add(ExitCandidate e) {
    if (result.length < cap && !result.contains(e.tag)) result.add(e.tag);
  }

  for (final e in subs.where((e) => e.tag == currentTag)) {
    add(e);
  }
  final known = subs.where((e) => e.latencyMs != null).toList()
    ..sort((a, b) => a.latencyMs!.compareTo(b.latencyMs!));
  // Region representatives first (fastest per region).
  final regionsSeen = <String>{};
  for (final e in known) {
    if (e.region.isNotEmpty && regionsSeen.add(e.region)) add(e);
  }
  for (final e in known) {
    add(e);
  }
  for (final e in subs.where((e) => e.latencyMs == null)) {
    add(e);
  }
  return result;
}

// ---------------------------------------------------------------------------
// Scoring / switch decision
// ---------------------------------------------------------------------------

/// 4K streaming line (user-confirmed defaults).
const double kStreamingGoodMbps = 25;
const int kStreamingGoodLatencyMs = 400;
const Duration kGroupSwitchCooldown = Duration(minutes: 10);

class ExitScore {
  final String tag;
  final ExitKind kind;
  final int? latencyMs;
  final double? bandwidthMbps;
  final int failures;

  /// Historical successful probes (success-rate memory). A node that
  /// measured 90ms once but failed the last 3 probes must not beat a
  /// steady 250ms node.
  final int successes;

  const ExitScore({
    required this.tag,
    required this.kind,
    this.latencyMs,
    this.bandwidthMbps,
    this.failures = 0,
    this.successes = 0,
  });

  bool get alive => latencyMs != null;
  bool get streamingGood =>
      alive &&
      (bandwidthMbps ?? 0) >= kStreamingGoodMbps &&
      latencyMs! <= kStreamingGoodLatencyMs;

  /// 0..1 historical success rate; no history = neutral 0.5.
  double get successRate {
    final total = successes + failures;
    return total == 0 ? 0.5 : successes / total;
  }

  /// Composite cost (lower = better): latency inflated by failure
  /// history, discounted by measured bandwidth. Real-device case:
  /// a 662ms current pick stayed selected while steadier ~200ms
  /// candidates existed — raw latency alone with stickiness kept it.
  double get compositeCost {
    if (!alive) return double.infinity;
    var cost = latencyMs!.toDouble();
    cost *= 1 + failures * 0.6;
    cost *= 1.6 - successRate; // rate 1 -> x0.6, rate 0 -> x1.6
    final bw = bandwidthMbps;
    if (bw != null && bw > 0) {
      // Bandwidth helps, bounded: 25Mbps halves cost, 100Mbps ~x0.35.
      cost *= 25 / (25 + bw);
    }
    return cost;
  }
}

/// Rank scores for a group. Streaming: bandwidth first (unknown
/// bandwidth estimated from latency tier, marked by caller), then
/// latency. Others: preference tier first, then latency, bandwidth
/// as tiebreak. Dead exits sink.
List<ExitScore> rankScores(ServiceGroup group, List<ExitScore> scores) {
  int rankOf(ExitKind kind) {
    if (group.streaming) return 0;
    var rank = group.exitPreference.length;
    for (var i = 0; i < group.exitPreference.length; i++) {
      if (kind.matchesPreference(group.exitPreference[i])) {
        rank = i;
        break;
      }
    }
    if (group.raceKinds.isNotEmpty &&
        group.raceKinds.any((p) => kind.matchesPreference(p))) {
      for (var i = 0; i < group.exitPreference.length; i++) {
        if (group.raceKinds.contains(group.exitPreference[i])) {
          rank = min(rank, i);
        }
      }
    }
    return rank;
  }

  double effectiveBw(ExitScore s) {
    if (s.bandwidthMbps != null) {
      // Measured bandwidth discounted by failure history and very
      // high latency (a fast-but-flaky exit buffers in practice).
      var bw = s.bandwidthMbps! * (0.4 + 0.6 * s.successRate);
      if ((s.latencyMs ?? 0) > 600) bw *= 0.6;
      return bw;
    }
    // No bandwidth data: rough latency-tier estimate so an unmeasured
    // fast-latency exit is not buried, but measured bandwidth wins.
    final ms = s.latencyMs;
    if (ms == null) return 0;
    // Capped well below a measured-good exit: an unmeasured guess
    // (e.g. WARP WireGuard with low latency) must never outrank a
    // subscription node with measured sustained bandwidth.
    if (ms <= 150) return 12;
    if (ms <= 300) return 8;
    if (ms <= 600) return 4;
    return 1;
  }

  final sorted = [...scores]
    ..sort((a, b) {
      if (a.alive != b.alive) return a.alive ? -1 : 1;
      final byTier = rankOf(a.kind).compareTo(rankOf(b.kind));
      if (byTier != 0) return byTier;
      if (group.streaming) {
        final byBw = effectiveBw(b).compareTo(effectiveBw(a));
        if (byBw != 0) return byBw;
        return (a.latencyMs ?? 1 << 30).compareTo(b.latencyMs ?? 1 << 30);
      }
      final byCost = a.compositeCost.compareTo(b.compositeCost);
      if (byCost != 0) return byCost;
      return (a.latencyMs ?? 1 << 30).compareTo(b.latencyMs ?? 1 << 30);
    });
  return sorted;
}

class GroupSwitchDecision {
  final bool shouldSwitch;
  final String? targetTag;
  final String reason;
  final bool notify;

  const GroupSwitchDecision.keep(this.reason)
    : shouldSwitch = false,
      targetTag = null,
      notify = false;
  const GroupSwitchDecision.switchTo(
    this.targetTag,
    this.reason, {
    this.notify = false,
  }) : shouldSwitch = true;
}

/// Decide a group selector switch from fresh scores. Sticky: good
/// enough stays; only death / collapse / clear degradation / manual
/// test completion moves it. Cooldown blocks automatic flapping
/// (death exempt).
GroupSwitchDecision decideGroupSwitch({
  required ServiceGroup group,
  required String currentTag,
  required List<ExitScore> scores,
  bool cooldownActive = false,
  bool afterManualTest = false,
  bool locked = false,
  double? playingThroughputMbps,
}) {
  if (locked) return const GroupSwitchDecision.keep('已固定当前节点');
  final ranked = rankScores(group, scores).where((s) => s.alive).toList();
  if (ranked.isEmpty) {
    return const GroupSwitchDecision.keep('全部候选探针失败，保持现状');
  }
  final best = ranked.first;
  ExitScore? current;
  for (final s in scores) {
    if (s.tag == currentTag) current = s;
  }
  final manual = group.manualExitTag.isNotEmpty;
  if (manual && !afterManualTest) {
    if (current != null && current.alive) {
      return const GroupSwitchDecision.keep('组内手动选择，尊重到底');
    }
    // Manual exit died: move to best and tell the user.
    if (best.tag != currentTag) {
      return GroupSwitchDecision.switchTo(
        best.tag,
        '手动出口已失效，切换到 ${best.tag}',
        notify: true,
      );
    }
    return const GroupSwitchDecision.keep('手动出口失效且无更好候选');
  }
  if (best.tag == currentTag) {
    return const GroupSwitchDecision.keep('当前已是最优');
  }
  final currentDead = current == null || !current.alive;
  if (currentDead) {
    return GroupSwitchDecision.switchTo(
      best.tag,
      '当前出口失效，切换到 ${best.tag}（${best.latencyMs}ms）',
      notify: manual,
    );
  }
  if (afterManualTest) {
    // User-triggered test: apply the measured best now (30ms /
    // bandwidth tolerance avoids pointless switches).
    if (group.streaming) {
      final curBw = current.bandwidthMbps ?? 0;
      final bestBw = best.bandwidthMbps ?? 0;
      if (bestBw > curBw * 1.2 || current.latencyMs! - best.latencyMs! > 30) {
        return GroupSwitchDecision.switchTo(
          best.tag,
          '测速完成，切换到最快 ${best.tag}',
          notify: true,
        );
      }
    } else if (current.latencyMs! - best.latencyMs! > 30) {
      return GroupSwitchDecision.switchTo(
        best.tag,
        '测速完成，切换到最快 ${best.tag}（${best.latencyMs}ms）',
        notify: true,
      );
    }
    return const GroupSwitchDecision.keep('测速完成，当前已最快');
  }
  // Clear degradation (current >=600ms while a <=400ms candidate is
  // >200ms faster, or composite cost 2x worse) is exempt from the
  // cooldown: stickiness must not pin a 662ms pick.
  final clearlyDegraded =
      current.latencyMs! >= 600 &&
      best.latencyMs! <= 400 &&
      current.latencyMs! - best.latencyMs! > 200;
  if (cooldownActive && !clearlyDegraded) {
    return const GroupSwitchDecision.keep('切换冷却中，不频繁换节点');
  }
  // Streaming stickiness: 4K-good current (or healthy live playback
  // throughput) stays even if a faster candidate exists.
  if (group.streaming) {
    final playingHealthy =
        playingThroughputMbps != null && playingThroughputMbps >= 20;
    // A measured candidate sustaining >1.8x the current bandwidth
    // wins even over a 4K-good current: official-client comparison
    // is ~60Mbps sustained; settling for 25 while 60+ exists is
    // exactly "不如官方流畅". Slow WARP WireGuard measured below a
    // subscription node is demoted by the same rule — no霸位.
    final bestMuchFaster =
        (best.bandwidthMbps ?? 0) > (current.bandwidthMbps ?? 0) * 1.8 &&
        (best.bandwidthMbps ?? 0) >= kStreamingGoodMbps;
    if ((current.streamingGood || playingHealthy) && !bestMuchFaster) {
      return const GroupSwitchDecision.keep('当前流媒体出口够用（粘性）');
    }
    if (bestMuchFaster && !playingHealthy) {
      return GroupSwitchDecision.switchTo(
        best.tag,
        '竞速测得 ${best.tag} 持续带宽 ${(best.bandwidthMbps!).toStringAsFixed(0)}Mbps，'
        '明显快于当前 ${(current.bandwidthMbps ?? 0).toStringAsFixed(0)}Mbps，切换',
      );
    }
    final collapsed =
        playingThroughputMbps != null && playingThroughputMbps < 8;
    final bestClearlyBetter =
        (best.bandwidthMbps ?? 0) >= kStreamingGoodMbps ||
        (best.bandwidthMbps ?? 0) > (current.bandwidthMbps ?? 0) * 1.5 ||
        current.latencyMs! > 1000;
    if (collapsed || bestClearlyBetter) {
      return GroupSwitchDecision.switchTo(
        best.tag,
        collapsed
            ? '播放吞吐持续塌陷，切换到 ${best.tag}'
            : '当前未达 4K 线且有明显更快候选，切换到 ${best.tag}',
      );
    }
    return const GroupSwitchDecision.keep('当前可用且无明显更好候选（粘性）');
  }
  // Non-streaming: within 1.5x of best latency and under 600ms stays.
  if (!clearlyDegraded &&
      current.latencyMs! <= best.latencyMs! * 1.5 &&
      current.latencyMs! < 600) {
    return const GroupSwitchDecision.keep('当前延迟够用（粘性）');
  }
  final degraded =
      clearlyDegraded ||
      (current.latencyMs! > kDegradedLatencyMs &&
          (best.latencyMs! * 2 < current.latencyMs! ||
              current.latencyMs! - best.latencyMs! > 500)) ||
      current.compositeCost > best.compositeCost * 2;
  if (degraded || current.latencyMs! > best.latencyMs! * 1.5) {
    return GroupSwitchDecision.switchTo(
      best.tag,
      '当前 ${current.latencyMs}ms 明显变差，切换到 ${best.tag}（${best.latencyMs}ms）',
    );
  }
  return const GroupSwitchDecision.keep('当前仍有竞争力（粘性）');
}

const int kDegradedLatencyMs = 1000;

// ---------------------------------------------------------------------------
// Status-card evaluation (numbers must match reality)
// ---------------------------------------------------------------------------

class GroupStatusEval {
  final bool ok;
  final bool warn;
  const GroupStatusEval(this.ok, this.warn);
}

/// ok = the CURRENT exit is verified alive (real handshake/latency),
/// whatever optional exits are missing. Proton not imported is an
/// informational note, never a whole-group failure when home (or any
/// current exit) is verified working — real-device: Copilot/Gemini
/// on 家宽JP-1 showed red solely for "Proton未接入".
/// warn = alive but degraded (streaming below the 4K line / bandwidth
/// unknown / region relaxed). Dead or unverified current = not ok.
GroupStatusEval evaluateGroupStatus({
  required bool currentAlive,
  required bool streaming,
  double? bandwidthMbps,
  bool regionRelaxed = false,
}) {
  if (!currentAlive) return const GroupStatusEval(false, true);
  final warn =
      regionRelaxed ||
      (streaming &&
          (bandwidthMbps == null || bandwidthMbps < kStreamingGoodMbps));
  return GroupStatusEval(true, warn);
}

// ---------------------------------------------------------------------------
// Probe budget (global, shared by all groups + auto-select)
// ---------------------------------------------------------------------------

/// Hard probe budget: total latency concurrency cap, bandwidth probe
/// globally single + 30min per-exit repeat guard + capped bytes,
/// everything pauses while playback/download is in progress.
class ProbeBudget {
  final int maxLatencyConcurrency;
  int _latencyInFlight = 0;
  bool _bandwidthInFlight = false;
  final Map<String, DateTime> _lastBandwidthAt = {};

  static const int bandwidthCapBytes = 4 * 1024 * 1024;
  static const Duration bandwidthTimeout = Duration(seconds: 10);
  static const Duration bandwidthRepeatGuard = Duration(minutes: 30);

  ProbeBudget({this.maxLatencyConcurrency = 6});

  int get latencyInFlight => _latencyInFlight;
  bool get bandwidthInFlight => _bandwidthInFlight;

  bool tryAcquireLatency({required bool playing}) {
    if (playing) return false;
    if (_latencyInFlight >= maxLatencyConcurrency) return false;
    _latencyInFlight++;
    return true;
  }

  void releaseLatency() {
    if (_latencyInFlight > 0) _latencyInFlight--;
  }

  bool tryAcquireBandwidth(
    String tag, {
    required bool playing,
    required DateTime now,
    bool force = false,
  }) {
    if (_bandwidthInFlight) return false;
    // Automatic probes never steal playback bandwidth and respect
    // the repeat guard; an explicit user tap (force) or a collapsed
    // playback recovery overrides both. The guard timestamp is only
    // recorded on SUCCESS (markBandwidthSuccess): previously a
    // failed probe burned the 30min guard, so one small-page
    // failure silently blocked every retry and the group stayed
    // on "未测带宽" forever.
    if (!force && playing) return false;
    final last = _lastBandwidthAt[tag];
    if (!force && last != null && now.difference(last) < bandwidthRepeatGuard) {
      return false;
    }
    _bandwidthInFlight = true;
    return true;
  }

  void markBandwidthSuccess(String tag, DateTime now) {
    _lastBandwidthAt[tag] = now;
  }

  void releaseBandwidth() => _bandwidthInFlight = false;

  DateTime? lastBandwidthAt(String tag) => _lastBandwidthAt[tag];
}

/// EMA smoothing for latency/bandwidth estimates (anti extreme swing).
double ema(double? previous, double sample, {double alpha = 0.4}) =>
    previous == null ? sample : previous + alpha * (sample - previous);
