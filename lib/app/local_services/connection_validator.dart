// Post-connect real-site validation: "connected" must mean a real site
// actually loads through the outbound traffic will use.
//
// Route chosen: official sing-box clash_api delay endpoint
// (GET /proxies/{tag}/delay with a real-site url) via ClashApi.getDelay.
// It probes a named outbound directly, so diversion rules / route.final
// cannot make a dead node look alive (a mixed-inbound HTTPS fetch could
// silently go direct and false-green). The urltest groups already probe
// the same real-site target (kRealSiteUrlTestUrl); this layer verifies
// the *effective* outbound after start/reload and, in auto mode, walks
// the candidate list until one candidate really opens the site.
//
// This file is pure orchestration: probing and pinning a candidate are
// injected callbacks, so unit tests mock ClashApi / the native side.
import 'dart:async';

/// Why a real-site probe failed, in user terms. Never collapse these
/// into a generic "failed": DNS vs timeout vs exit-blocked vs core-down
/// need different fixes.
enum ConnectionFailureCategory {
  dns,
  timeout,
  exitBlocked,
  coreNotRunning,
  nodeUnreachable,
  unknown,
}

extension ConnectionFailureCategoryLabel on ConnectionFailureCategory {
  /// Short Chinese label shown to the user.
  String get label => switch (this) {
    ConnectionFailureCategory.dns => 'DNS 解析失败',
    ConnectionFailureCategory.timeout => '连接超时',
    ConnectionFailureCategory.exitBlocked => '出口被拦/地区限制',
    ConnectionFailureCategory.coreNotRunning => '核心未启动',
    ConnectionFailureCategory.nodeUnreachable => '节点不可达',
    ConnectionFailureCategory.unknown => '未知原因',
  };

  String get code => name;
}

/// Classify a probe error message (from the core via clash_api, or from
/// our own clash_api HTTP client) into a [ConnectionFailureCategory].
///
/// Our client wraps transport failures as "clash_api METHOD PATH
/// failed (core not running?): ..."; that prefix means the control
/// plane itself is unreachable, i.e. the core is not up — distinct from
/// a node dial error reported *by* the core in a delay response.
ConnectionFailureCategory classifyProbeError(String message) {
  final m = message.toLowerCase();
  if (m.startsWith('clash_api ') || m.contains('core not running')) {
    return ConnectionFailureCategory.coreNotRunning;
  }
  // DNS first: "dns query timeout" is a DNS problem, not a node timeout.
  if (m.contains('no such host') ||
      m.contains('name resolution') ||
      m.contains('server misbehaving') ||
      m.contains('nxdomain') ||
      m.contains('dns') ||
      m.contains('lookup ')) {
    return ConnectionFailureCategory.dns;
  }
  if (m.contains('403') ||
      m.contains('forbidden') ||
      m.contains('451') ||
      m.contains('blocked') ||
      m.contains('captcha') ||
      m.contains('access denied') ||
      m.contains('not available in your country') ||
      m.contains('geo') && m.contains('restrict') ||
      m.contains('tls handshake') ||
      m.contains('handshake failure') ||
      m.contains('certificate') ||
      m.contains('connection reset') ||
      m.contains('reset by peer')) {
    return ConnectionFailureCategory.exitBlocked;
  }
  if (m.contains('timeout') ||
      m.contains('timed out') ||
      m.contains('deadline exceeded') ||
      m.contains('i/o timeout')) {
    return ConnectionFailureCategory.timeout;
  }
  if (m.contains('connection refused') ||
      m.contains('network is unreachable') ||
      m.contains('no route to host') ||
      m.contains('authentication') ||
      m.contains('unauthorized') ||
      m.contains('invalid uuid') ||
      m.contains('dial tcp') ||
      m.contains('dial udp')) {
    return ConnectionFailureCategory.nodeUnreachable;
  }
  return ConnectionFailureCategory.unknown;
}

class ProbeResult {
  const ProbeResult({
    required this.tag,
    required this.targetUrl,
    required this.ok,
    this.delayMs,
    this.category,
    this.detail = '',
  });

  factory ProbeResult.success(String tag, String targetUrl, int delayMs) =>
      ProbeResult(tag: tag, targetUrl: targetUrl, ok: true, delayMs: delayMs);

  factory ProbeResult.failure(
    String tag,
    String targetUrl,
    String detail, {
    ConnectionFailureCategory? category,
  }) => ProbeResult(
    tag: tag,
    targetUrl: targetUrl,
    ok: false,
    category: category ?? classifyProbeError(detail),
    detail: detail,
  );

  final String tag;
  final String targetUrl;
  final bool ok;
  final int? delayMs;
  final ConnectionFailureCategory? category;
  final String detail;

  @override
  String toString() => ok
      ? 'ProbeResult($tag ok ${delayMs}ms $targetUrl)'
      : 'ProbeResult($tag ${category?.code} $targetUrl: $detail)';
}

/// Probe one outbound tag against [targetUrl]. Implementations must
/// return a failure [ProbeResult], not throw, for ordinary failures.
typedef RealSiteProbe =
    Future<ProbeResult> Function(
      String tag,
      String targetUrl,
      Duration timeout,
    );

/// Make traffic actually leave through [tag] (regenerate config pinning
/// the urltest group to it + reload the core). Returns null on success
/// or an error detail string.
typedef PinCandidate = Future<String?> Function(String tag);

/// Probe the *actual traffic path* (mixed inbound HTTPS fetch of
/// [targetUrl], tag-agnostic). On device the clash_api delay path
/// false-negatived on every node while real traffic flowed (delay
/// dials the hostname through the outbound with Go's TLS stack and
/// no injected cert store on Android libbox; browser traffic uses
/// fakeip + the app/OS TLS stack). The traffic probe is therefore
/// tried first: if the real path opens the real site, that is the
/// ground truth the user cares about. Per-candidate delay remains
/// the fallback for walking candidates when traffic fails.
typedef TrafficProbe =
    Future<ProbeResult> Function(String targetUrl, Duration timeout);

enum ValidationMode {
  /// urltest auto-select: walk candidates, switch on failure.
  auto,

  /// User picked this exact node: try it first; if it is dead, fall
  /// back to the auto candidates and SAY so (real-device: a manual
  /// node timed out and traffic stayed pinned to the dead node).
  /// Never silently, never stuck.
  manual,

  /// User picked direct: validate direct, never switch.
  direct,

  /// User picked block: sites are blocked by design; validation is
  /// skipped explicitly rather than failing forever.
  block,
}

class CandidateNode {
  const CandidateNode(this.tag, {this.latencyMs});
  final String tag;

  /// Last measured real-site delay, if known. Unknown sorts after known.
  final int? latencyMs;
}

/// Order candidates for validation: known-fastest first, unknown next,
/// stable for ties. [currentPick] (the urltest group's current winner)
/// goes first when present: if it really works, no pin/reload is needed
/// and urltest keeps its full member list for later failover.
List<String> orderCandidates(
  List<CandidateNode> candidates, {
  String? currentPick,
}) {
  final seen = <String>{};
  final indexed = <(int, CandidateNode)>[];
  for (var i = 0; i < candidates.length; i++) {
    if (candidates[i].tag.isEmpty || !seen.add(candidates[i].tag)) continue;
    indexed.add((i, candidates[i]));
  }
  indexed.sort((a, b) {
    final la = a.$2.latencyMs;
    final lb = b.$2.latencyMs;
    if (la != null && lb != null && la != lb) return la.compareTo(lb);
    if (la != null && lb == null) return -1;
    if (la == null && lb != null) return 1;
    return a.$1.compareTo(b.$1);
  });
  final tags = indexed.map((e) => e.$2.tag).toList();
  if (currentPick != null && tags.remove(currentPick)) {
    tags.insert(0, currentPick);
  }
  return tags;
}

class ValidationOptions {
  const ValidationOptions({
    this.maxCandidates = 6,
    this.perProbeTimeout = const Duration(seconds: 8),
    this.totalBudget = const Duration(seconds: 75),
    this.coreReadyRetries = 4,
    this.coreReadyRetryDelay = const Duration(seconds: 1),
  });

  /// Upper bound on candidates tried in auto mode.
  final int maxCandidates;

  /// Per-probe timeout handed to the clash_api delay call.
  final Duration perProbeTimeout;

  /// Stop starting new candidate probes after this long (the first
  /// candidate is always tried). Bounds "connecting" when every node
  /// is dead instead of hanging for minutes.
  final Duration totalBudget;

  /// clash_api may lag native start by a moment; retry a
  /// core-not-running probe this many times before declaring it.
  final int coreReadyRetries;
  final Duration coreReadyRetryDelay;
}

class ValidationRequest {
  const ValidationRequest({
    required this.mode,
    required this.candidates,
    required this.targetUrl,
    this.currentPick,
    this.classifyTargetUrl,
    this.options = const ValidationOptions(),
  });

  final ValidationMode mode;

  /// Ordered candidate tags (see [orderCandidates]). Manual/direct
  /// pass exactly one.
  final List<String> candidates;

  /// Real site that must open (default YouTube; user-configurable via
  /// the urlTest setting, generate_204 values are upgraded upstream).
  final String targetUrl;

  /// urltest group's current winner, if known.
  final String? currentPick;

  /// Second real site probed once after total failure to tell
  /// "exit blocked for the target site" apart from "node dead":
  /// if this opens but [targetUrl] does not, the exit is blocked.
  /// Null disables the extra probe.
  final String? classifyTargetUrl;

  final ValidationOptions options;
}

class ValidationOutcome {
  const ValidationOutcome({
    required this.ok,
    this.validatedTag,
    this.pinned = false,
    this.skipped = false,
    this.cancelled = false,
    this.fellBack = false,
    this.category,
    this.attempts = const [],
    this.message = '',
  });

  final bool ok;

  /// Outbound tag proven to open the target site.
  final String? validatedTag;

  /// True when config was regenerated pinning urltest to
  /// [validatedTag] (winner was not the urltest group's current pick).
  final bool pinned;

  /// True for block mode: validation intentionally not run.
  final bool skipped;

  final bool cancelled;

  /// Manual pick was dead and a fallback candidate took over.
  final bool fellBack;
  final ConnectionFailureCategory? category;
  final List<ProbeResult> attempts;

  /// User-facing summary. On failure it carries the category label and
  /// per-candidate reasons; it never claims success.
  final String message;
}

class ConnectionValidator {
  ConnectionValidator({
    required this.probe,
    this.trafficProbe,
    this.pin,
    Future<void> Function(Duration)? sleep,
    DateTime Function()? now,
    this.onAttempt,
  }) : _sleep = sleep ?? Future.delayed,
       _now = now ?? DateTime.now;

  final RealSiteProbe probe;
  final TrafficProbe? trafficProbe;

  /// Required in auto mode to switch candidates; when null, a passing
  /// candidate that is not the current pick is still reported ok but
  /// with pinned=false (caller must not claim traffic uses it).
  final PinCandidate? pin;

  final void Function(ProbeResult)? onAttempt;
  final Future<void> Function(Duration) _sleep;
  final DateTime Function() _now;

  Future<ProbeResult> _probeWithCoreRetry(
    String tag,
    String targetUrl,
    ValidationOptions options,
    List<ProbeResult> attempts,
    bool Function() isCancelled,
  ) async {
    var result = await probe(tag, targetUrl, options.perProbeTimeout);
    attempts.add(result);
    onAttempt?.call(result);
    var retries = 0;
    while (!result.ok &&
        result.category == ConnectionFailureCategory.coreNotRunning &&
        retries < options.coreReadyRetries &&
        !isCancelled()) {
      retries++;
      await _sleep(options.coreReadyRetryDelay);
      if (isCancelled()) break;
      result = await probe(tag, targetUrl, options.perProbeTimeout);
      attempts.add(result);
      onAttempt?.call(result);
    }
    return result;
  }

  Future<ValidationOutcome> validate(
    ValidationRequest request, {
    bool Function()? isCancelled,
  }) async {
    final cancelled = isCancelled ?? () => false;
    final attempts = <ProbeResult>[];

    if (request.mode == ValidationMode.block) {
      return const ValidationOutcome(
        ok: true,
        skipped: true,
        message: '已选择阻断（block），按设计不做真实站点验证',
      );
    }
    if (request.candidates.isEmpty) {
      return const ValidationOutcome(
        ok: false,
        category: ConnectionFailureCategory.nodeUnreachable,
        message: '[节点不可达] 没有可验证的候选节点，拒绝显示已连接',
      );
    }

    final options = request.options;

    // Ground truth first: does the real traffic path open the real
    // site right now? (See TrafficProbe.) A pass here means the
    // user can browse, whatever per-node delay says.
    if (trafficProbe != null && !cancelled()) {
      final traffic = await trafficProbe!(
        request.targetUrl,
        options.perProbeTimeout,
      );
      attempts.add(traffic);
      onAttempt?.call(traffic);
      if (cancelled()) return _cancelled(attempts);
      if (traffic.ok) {
        return ValidationOutcome(
          ok: true,
          validatedTag: request.currentPick ?? request.candidates.first,
          attempts: attempts,
          message:
              '真实站点验证通过：实际流量已打开 ${request.targetUrl}'
              '（${traffic.delayMs}ms）',
        );
      }
      if (traffic.category == ConnectionFailureCategory.coreNotRunning) {
        return _failure(request, attempts, traffic.category);
      }
    }

    final limit =
        request.mode == ValidationMode.auto ||
            request.mode == ValidationMode.manual
        ? options.maxCandidates
        : 1;
    final candidates = request.candidates.take(limit).toList();
    final started = _now();

    for (var i = 0; i < candidates.length; i++) {
      if (cancelled()) return _cancelled(attempts);
      if (i > 0 && _now().difference(started) > options.totalBudget) {
        break;
      }
      final tag = candidates[i];
      final result = await _probeWithCoreRetry(
        tag,
        request.targetUrl,
        options,
        attempts,
        cancelled,
      );
      if (cancelled()) return _cancelled(attempts);
      if (!result.ok) {
        // Switching nodes cannot fix a core that never came up.
        if (result.category == ConnectionFailureCategory.coreNotRunning) {
          return _failure(request, attempts, result.category);
        }
        continue;
      }

      // Probe passed. In auto mode traffic must actually use this
      // candidate: if urltest's current pick is someone else (or
      // unknown), pin the group to the winner and re-probe after the
      // reload, so "connected" describes the real traffic path.
      final fellBack =
          request.mode == ValidationMode.manual &&
          tag != request.candidates.first;
      final needsPin =
          (request.mode == ValidationMode.auto || fellBack) &&
          pin != null &&
          request.currentPick != tag;
      if (!needsPin) {
        return ValidationOutcome(
          ok: true,
          validatedTag: tag,
          fellBack: fellBack,
          attempts: attempts,
          message: fellBack
              ? '手动选择的节点已失效，已自动切换到 $tag 并验证通过'
                    '（${result.delayMs}ms）'
              : '真实站点验证通过：$tag 打开 ${request.targetUrl}'
                    '（${result.delayMs}ms）',
        );
      }
      final pinError = await pin!(tag);
      if (cancelled()) return _cancelled(attempts);
      if (pinError != null) {
        final pinFailure = ProbeResult.failure(
          tag,
          request.targetUrl,
          '切换到候选节点失败: $pinError',
          category: ConnectionFailureCategory.coreNotRunning,
        );
        attempts.add(pinFailure);
        onAttempt?.call(pinFailure);
        continue;
      }
      final confirm = await _probeWithCoreRetry(
        tag,
        request.targetUrl,
        options,
        attempts,
        cancelled,
      );
      if (cancelled()) return _cancelled(attempts);
      if (confirm.ok) {
        return ValidationOutcome(
          ok: true,
          validatedTag: tag,
          pinned: true,
          fellBack: fellBack,
          attempts: attempts,
          message: fellBack
              ? '手动选择的节点已失效，已自动切换到 $tag 并验证通过'
                    '（${confirm.delayMs}ms）'
              : '真实站点验证通过：已自动切换到 $tag 打开 '
                    '${request.targetUrl}（${confirm.delayMs}ms）',
        );
      }
      if (confirm.category == ConnectionFailureCategory.coreNotRunning) {
        return _failure(request, attempts, confirm.category);
      }
      // Pinned candidate died on reload; keep walking the list.
    }

    // Total failure: one classify probe separates exit-blocked from
    // node-dead when the primary target failed everywhere.
    ConnectionFailureCategory? category;
    final classifyTarget = request.classifyTargetUrl;
    if (classifyTarget != null &&
        classifyTarget.isNotEmpty &&
        classifyTarget != request.targetUrl &&
        !cancelled()) {
      final tag = candidates.first;
      final classify = await probe(
        tag,
        classifyTarget,
        options.perProbeTimeout,
      );
      attempts.add(classify);
      onAttempt?.call(classify);
      if (classify.ok) {
        category = ConnectionFailureCategory.exitBlocked;
      }
    }
    return _failure(request, attempts, category);
  }

  ValidationOutcome _cancelled(List<ProbeResult> attempts) => ValidationOutcome(
    ok: false,
    cancelled: true,
    attempts: attempts,
    message: '[已取消] 连接验证被取消，未显示已连接',
  );

  ValidationOutcome _failure(
    ValidationRequest request,
    List<ProbeResult> attempts,
    ConnectionFailureCategory? forcedCategory,
  ) {
    final failures = attempts
        .where((a) => !a.ok && a.targetUrl == request.targetUrl)
        .toList();
    final category =
        forcedCategory ??
        _headlineCategory(failures.map((a) => a.category).toList());
    // Truncate hard: this message is shown in a phone dialog and
    // screenshotted back for diagnosis. Listing every candidate with
    // its full generic detail pushed the core log (the part that
    // names the real dial error) off the screen. Show at most 3
    // candidates, detail clipped, and count the rest.
    final perCandidate = <String>[];
    final seenTags = <String>{};
    var uniqueFailures = 0;
    for (final failure in failures) {
      if (!seenTags.add(failure.tag)) continue;
      uniqueFailures++;
      if (perCandidate.length >= 3) continue;
      var detail = failure.detail.trim();
      if (detail.length > 140) detail = '${detail.substring(0, 140)}…';
      perCandidate.add(
        '${failure.tag}: ${failure.category?.label ?? '失败'}'
        '${detail.isEmpty ? '' : ' ($detail)'}',
      );
    }
    if (uniqueFailures > perCandidate.length) {
      perCandidate.add('…等共 $uniqueFailures 个候选节点全部未通过');
    }
    final modeHint = switch (request.mode) {
      ValidationMode.manual => '手动选择的节点未通过验证，自动候选也全部未通过。',
      ValidationMode.direct => '直连未通过验证。',
      ValidationMode.auto => '已自动尝试候选节点，全部未通过。',
      ValidationMode.block => '',
    };
    return ValidationOutcome(
      ok: false,
      category: category,
      attempts: attempts,
      message:
          '[${category.label}] 真实站点 ${request.targetUrl} 打不开，'
          '未验证通过。$modeHint${perCandidate.join('；')}',
    );
  }

  /// Majority category; ties break toward the most actionable cause.
  static ConnectionFailureCategory _headlineCategory(
    List<ConnectionFailureCategory?> categories,
  ) {
    final counts = <ConnectionFailureCategory, int>{};
    for (final category in categories) {
      if (category == null) continue;
      counts[category] = (counts[category] ?? 0) + 1;
    }
    if (counts.isEmpty) return ConnectionFailureCategory.unknown;
    const priority = [
      ConnectionFailureCategory.coreNotRunning,
      ConnectionFailureCategory.dns,
      ConnectionFailureCategory.exitBlocked,
      ConnectionFailureCategory.timeout,
      ConnectionFailureCategory.nodeUnreachable,
      ConnectionFailureCategory.unknown,
    ];
    var best = ConnectionFailureCategory.unknown;
    var bestCount = -1;
    for (final category in priority) {
      final count = counts[category] ?? 0;
      if (count > bestCount) {
        best = category;
        bestCount = count;
      }
    }
    return best;
  }
}
