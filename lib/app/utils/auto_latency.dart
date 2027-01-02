// Automatic latency refresh + node switching policy (pure logic).
//
// Why this exists: reopening the app showed yesterday's latency
// numbers and kept using the old node until the user manually
// re-tested; a manually picked node could rot to 2000ms+ while a
// 231ms node sat unused in the list (user screenshots, 2027-01-02).
//
// Policy (deliberately conservative, anti-flap):
// * On app resume / reopen, if the newest latency measurement is
//   older than [staleThreshold] (or there is none), re-probe a small
//   candidate subset — never all 600+ nodes across subscriptions.
// * While connected, a periodic check (every [degradedCheckInterval])
//   re-probes the current node plus a few candidates; switching
//   only happens when the current node is dead or clearly degraded
//   (> [degradedThresholdMs] and a candidate is less than half as
//   slow or >500ms faster), then a [switchCooldown] applies.
// * A manually picked node is respected while it is usable: on
//   resume it is only replaced when dead/degraded, and then the
//   switch is flagged [SwitchDecision.notify] so the UI must tell
//   the user — never a silent override. In auto (urltest) mode the
//   core already picks the fastest; we just force a re-probe.
// * Candidates are drawn across ALL enabled subscriptions: current
//   node + each subscription's historically fastest few + a small
//   sample of never-measured nodes, so a second subscription is
//   never ignored and new nodes can still surface.
import 'dart:math';

/// Latency data older than this is stale and refreshed on resume.
const Duration kLatencyStaleThreshold = Duration(minutes: 10);

/// Current node slower than this counts as clearly degraded.
const int kDegradedThresholdMs = 1000;

/// How often the connected-state degraded check runs.
const Duration kDegradedCheckInterval = Duration(minutes: 3);

/// After an automatic switch, no further automatic switch for this
/// long (the degraded check still refreshes displayed latencies).
const Duration kAutoSwitchCooldown = Duration(minutes: 10);

/// Historically fastest nodes probed per subscription.
const int kCandidatesPerGroup = 12;

/// Never-measured nodes sampled per subscription per refresh.
const int kUnknownSamplePerGroup = 4;

/// One node considered for probing/switching. [delayMs] is the last
/// known (historical) or freshly measured delay; null = unknown or
/// the last probe failed.
class LatencyCandidate {
  final String groupid;
  final String tag;
  final int? delayMs;

  const LatencyCandidate({
    required this.groupid,
    required this.tag,
    this.delayMs,
  });

  LatencyCandidate withDelay(int? delay) =>
      LatencyCandidate(groupid: groupid, tag: tag, delayMs: delay);

  @override
  String toString() => '$groupid/$tag=${delayMs ?? "?"}ms';
}

/// True when there is no measurement timestamp at all, or the newest
/// measurement is older than [threshold]. A timestamp in the future
/// (clock skew) counts as fresh, not stale.
bool isLatencyStale(
  DateTime? newestMeasurement,
  DateTime now, {
  Duration threshold = kLatencyStaleThreshold,
}) {
  if (newestMeasurement == null) return true;
  return now.difference(newestMeasurement) > threshold;
}

/// Pick the probe subset across all subscription [groups].
///
/// Order: current node first (always probed), then each group's
/// historically fastest [perGroupTop] nodes, then up to
/// [unknownSample] never-measured nodes per group (seeded [random]
/// for tests). Duplicates (same group+tag) are removed; a node that
/// appears in two subscriptions keeps both entries because switching
/// must know which subscription it belongs to — but probing is by
/// tag, so callers dedupe by tag when measuring if they wish.
List<LatencyCandidate> pickCandidates({
  required List<List<LatencyCandidate>> groups,
  LatencyCandidate? current,
  int perGroupTop = kCandidatesPerGroup,
  int unknownSample = kUnknownSamplePerGroup,
  Random? random,
}) {
  final result = <LatencyCandidate>[];
  final seen = <String>{};
  void add(LatencyCandidate c) {
    if (seen.add('${c.groupid}\u0000${c.tag}')) result.add(c);
  }

  if (current != null) add(current);
  final rng = random ?? Random();
  for (final group in groups) {
    final known = group.where((c) => c.delayMs != null).toList()
      ..sort((a, b) => a.delayMs!.compareTo(b.delayMs!));
    for (final c in known.take(perGroupTop)) {
      add(c);
    }
    final unknown = group.where((c) => c.delayMs == null).toList()
      ..shuffle(rng);
    for (final c in unknown.take(unknownSample)) {
      add(c);
    }
  }
  return result;
}

enum SwitchAction {
  /// Keep the current node.
  keep,

  /// Switch to the best candidate (auto mode, or resume refresh).
  switchToBest,

  /// Switch, and the UI must visibly tell the user (manual pick was
  /// overridden because it died / clearly degraded).
  switchAndNotify,
}

class SwitchDecision {
  final SwitchAction action;
  final LatencyCandidate? target;
  final String reason;

  const SwitchDecision(this.action, this.target, this.reason);

  bool get shouldSwitch => action != SwitchAction.keep;
  bool get notify => action == SwitchAction.switchAndNotify;
}

/// Decide whether to move off the current node after a fresh probe.
///
/// [currentDelayMs] is the freshly measured current delay (null when
/// the probe failed — [currentFailed] distinguishes "failed" from
/// "not measured"). [best] is the fastest freshly measured candidate
/// other than the current node. [manualSelection] is true when the
/// user picked a concrete node instead of auto-select.
/// [resumeRefresh] marks the reopen/resume path, where a clearly
/// better node may replace a still-usable one in auto mode.
SwitchDecision decideSwitch({
  required int? currentDelayMs,
  required bool currentFailed,
  required LatencyCandidate? best,
  required bool manualSelection,
  required bool cooldownActive,
  required bool resumeRefresh,
  bool locked = false,
  bool afterManualTest = false,
}) {
  // User explicitly locked the current node: refresh numbers only,
  // never switch (even if it died — that was their choice).
  if (locked) {
    return const SwitchDecision(
      SwitchAction.keep,
      null,
      'current node locked by user setting',
    );
  }
  if (best == null || best.delayMs == null) {
    return const SwitchDecision(
      SwitchAction.keep,
      null,
      'no usable candidate measured',
    );
  }
  if (cooldownActive) {
    return const SwitchDecision(
      SwitchAction.keep,
      null,
      'auto-switch cooldown active',
    );
  }
  final bestMs = best.delayMs!;

  // Current node is dead: must move, manual pick or not.
  if (currentFailed || currentDelayMs == null) {
    return SwitchDecision(
      manualSelection
          ? SwitchAction.switchAndNotify
          : SwitchAction.switchToBest,
      best,
      'current node failed its probe, best candidate ${bestMs}ms',
    );
  }

  // Clearly degraded: >1000ms and a candidate less than half as
  // slow or more than 500ms faster (e.g. 2121ms current, 231ms
  // candidate). Applies in both modes; manual gets a notice.
  final degraded =
      currentDelayMs > kDegradedThresholdMs &&
      (bestMs * 2 < currentDelayMs || currentDelayMs - bestMs > 500);
  if (degraded) {
    return SwitchDecision(
      manualSelection
          ? SwitchAction.switchAndNotify
          : SwitchAction.switchToBest,
      best,
      'current node degraded to ${currentDelayMs}ms, '
      'best candidate ${bestMs}ms',
    );
  }

  // After a user-triggered speed test, apply the result
  // immediately: switch to the fastest measured node instead of
  // making the user tap "auto select" again (user feedback
  // 2027-01-02). 30ms tolerance avoids a pointless reload when the
  // current node is effectively tied for fastest. Always notified.
  if (afterManualTest) {
    if (currentDelayMs - bestMs > 30) {
      return SwitchDecision(
        SwitchAction.switchAndNotify,
        best,
        'manual test finished: applying fastest ${bestMs}ms '
        'over current ${currentDelayMs}ms',
      );
    }
    return const SwitchDecision(
      SwitchAction.keep,
      null,
      'manual test finished: current node already fastest',
    );
  }

  // Manual pick still usable: respect it. The refreshed latencies
  // are shown, but we do not silently move the user.
  if (manualSelection) {
    return const SwitchDecision(
      SwitchAction.keep,
      null,
      'manual selection still usable',
    );
  }

  // Auto mode on resume: move only when clearly better (at least
  // 150ms and 30% faster) so playback is not flapped for noise.
  // Between resumes the core urltest group (3m interval, 50ms
  // tolerance) owns switching; this path only covers the reopen
  // case where its history is stale.
  if (resumeRefresh &&
      currentDelayMs - bestMs >= 150 &&
      bestMs < currentDelayMs * 0.7) {
    return SwitchDecision(
      SwitchAction.switchToBest,
      best,
      'resume refresh: best ${bestMs}ms clearly faster than '
      'current ${currentDelayMs}ms',
    );
  }

  return const SwitchDecision(
    SwitchAction.keep,
    null,
    'current node still competitive (sticky)',
  );
}
