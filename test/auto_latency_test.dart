import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/auto_latency.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';

LatencyCandidate c(String group, String tag, int? ms) =>
    LatencyCandidate(groupid: group, tag: tag, delayMs: ms);

void main() {
  group('isLatencyStale', () {
    final now = DateTime(2027, 1, 2, 12);
    test('no timestamp is stale (triggers refresh)', () {
      expect(isLatencyStale(null, now), isTrue);
    });
    test('fresh measurement does not trigger', () {
      expect(
        isLatencyStale(now.subtract(const Duration(minutes: 9)), now),
        isFalse,
      );
    });
    test('older than 10 minutes is stale', () {
      expect(
        isLatencyStale(now.subtract(const Duration(minutes: 11)), now),
        isTrue,
      );
    });
    test('future timestamp (clock skew) is not stale', () {
      expect(isLatencyStale(now.add(const Duration(minutes: 5)), now), isFalse);
    });
  });

  group('pickCandidates across subscriptions', () {
    test('current + fastest per group from BOTH subscriptions', () {
      final muse = [for (var i = 0; i < 326; i++) c('muse', 'm$i', 200 + i)];
      final pannel = [
        for (var i = 0; i < 280; i++) c('pannel', 'p$i', 150 + i),
      ];
      final picked = pickCandidates(
        groups: [muse, pannel],
        current: c('muse', 'm300', 2121),
        random: Random(1),
      );
      // Current first, bounded subset, both subscriptions present.
      expect(picked.first.tag, 'm300');
      expect(picked.length, lessThanOrEqualTo(1 + 12 + 12));
      expect(picked.where((e) => e.groupid == 'muse').length, 13);
      expect(picked.where((e) => e.groupid == 'pannel').length, 12);
      expect(picked.map((e) => e.tag), contains('p0'));
      expect(picked.map((e) => e.tag), contains('m0'));
    });

    test('unmeasured nodes are sampled, known fastest preferred', () {
      final group = [
        c('g', 'slow', 900),
        c('g', 'fast', 100),
        for (var i = 0; i < 50; i++) c('g', 'u$i', null),
      ];
      final picked = pickCandidates(
        groups: [group],
        perGroupTop: 1,
        unknownSample: 4,
        random: Random(2),
      );
      expect(picked.first.tag, 'fast');
      expect(picked.length, 5);
    });

    test('no history at all still yields a bounded subset', () {
      final group = [for (var i = 0; i < 326; i++) c('g', 'n$i', null)];
      final picked = pickCandidates(groups: [group], random: Random(3));
      expect(picked.length, kUnknownSamplePerGroup);
    });
  });

  group('decideSwitch', () {
    SwitchDecision decide({
      int? current = 2121,
      bool failed = false,
      LatencyCandidate? best,
      bool manual = true,
      bool cooldown = false,
      bool resume = false,
    }) => decideSwitch(
      currentDelayMs: current,
      currentFailed: failed,
      best: best ?? c('pannel', 'p0', 231),
      manualSelection: manual,
      cooldownActive: cooldown,
      resumeRefresh: resume,
    );

    test('screenshot case: manual 2121ms vs 231ms -> switch + notify', () {
      final d = decide();
      expect(d.action, SwitchAction.switchAndNotify);
      expect(d.notify, isTrue);
      expect(d.target!.tag, 'p0');
    });

    test('degraded in auto mode switches without manual notice', () {
      final d = decide(manual: false);
      expect(d.action, SwitchAction.switchToBest);
      expect(d.notify, isFalse);
    });

    test('dead current must switch even if manual', () {
      final d = decide(current: null, failed: true, best: c('g', 'x', 800));
      expect(d.action, SwitchAction.switchAndNotify);
    });

    test('manual usable node is respected (sticky)', () {
      final d = decide(current: 300, best: c('g', 'x', 120));
      expect(d.action, SwitchAction.keep);
    });

    test('degraded but candidate not much better -> keep', () {
      // 1100ms current, 900ms best: not half, not >500ms faster.
      final d = decide(current: 1100, best: c('g', 'x', 900));
      expect(d.action, SwitchAction.keep);
    });

    test('cooldown blocks switching', () {
      final d = decide(cooldown: true);
      expect(d.action, SwitchAction.keep);
    });

    test('no usable candidate -> keep', () {
      final d = decide(best: c('g', 'x', null));
      expect(d.action, SwitchAction.keep);
    });

    test('locked node never switches, even dead/degraded', () {
      expect(
        decideSwitch(
          currentDelayMs: null,
          currentFailed: true,
          best: c('g', 'x', 100),
          manualSelection: true,
          cooldownActive: false,
          resumeRefresh: true,
          locked: true,
          afterManualTest: true,
        ).action,
        SwitchAction.keep,
      );
    });

    test('after manual test: apply fastest, no extra tap needed', () {
      // Usable manual node 300ms, fastest measured 120ms -> switch.
      final d = decideSwitch(
        currentDelayMs: 300,
        currentFailed: false,
        best: c('pannel', 'p0', 120),
        manualSelection: true,
        cooldownActive: false,
        resumeRefresh: false,
        afterManualTest: true,
      );
      expect(d.action, SwitchAction.switchAndNotify);
      // Effectively tied (within 30ms): keep, no pointless reload.
      expect(
        decideSwitch(
          currentDelayMs: 140,
          currentFailed: false,
          best: c('pannel', 'p0', 120),
          manualSelection: true,
          cooldownActive: false,
          resumeRefresh: false,
          afterManualTest: true,
        ).action,
        SwitchAction.keep,
      );
    });

    test('auto resume: clearly better switches, marginal does not', () {
      expect(
        decide(
          current: 600,
          best: c('g', 'x', 200),
          manual: false,
          resume: true,
        ).action,
        SwitchAction.switchToBest,
      );
      expect(
        decide(
          current: 300,
          best: c('g', 'x', 250),
          manual: false,
          resume: true,
        ).action,
        SwitchAction.keep,
      );
      // Same numbers outside resume: core urltest owns it, keep.
      expect(
        decide(current: 600, best: c('g', 'x', 200), manual: false).action,
        SwitchAction.keep,
      );
    });
  });

  group('latency history persistence', () {
    test('history + timestamp + display value survive restart', () {
      final config = ProxyConfig()
        ..groupid = 'muse'
        ..tag = 'node-a'
        ..type = 'vless'
        ..latency = '231'
        ..latencyHistoryMs = 231
        ..latencyUpdatedAtMs = 1767312000000;
      final restored = ProxyConfig()..fromJson(config.toJson());
      expect(restored.latency, '231');
      expect(restored.latencyHistoryMs, 231);
      expect(restored.latencyUpdatedAtMs, 1767312000000);
    });
  });
}
