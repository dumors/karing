import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/service_groups.dart';

ExitCandidate sub(String tag, String region, int? ms) => ExitCandidate(
  tag: tag,
  kind: ExitKind.subscription,
  label: tag,
  region: region,
  latencyMs: ms,
);

void main() {
  group('region detection', () {
    test('flag, chinese, english, code', () {
      expect(detectRegionFromName('🇯🇵 Tokyo 01'), 'JP');
      expect(detectRegionFromName('日本-大阪-02'), 'JP');
      expect(detectRegionFromName('Singapore SG-1'), 'SG');
      expect(detectRegionFromName('[US] Los Angeles'), 'US');
      expect(detectRegionFromName('美国硅谷'), 'US');
      expect(detectRegionFromName('HK-香港'), 'HK');
    });
    test('no false positives inside words', () {
      expect(detectRegionFromName('Australia Sydney'), 'AU');
      expect(detectRegionFromName('Premium Node 01'), '');
      expect(detectRegionFromName('JUST-FAST'), '');
    });
  });

  group('planner', () {
    final exits = [
      sub('jp-fast', 'JP', 219),
      sub('us-slow', 'US', 548),
      sub('sg-1', 'SG', 180),
      const ExitCandidate(
        tag: 'proton-nl',
        kind: ExitKind.proton,
        label: 'Proton-NL',
        region: 'NL',
        latencyMs: 300,
      ),
      const ExitCandidate(
        tag: 'home-1',
        kind: ExitKind.home,
        label: '家宽JP-1',
        region: 'JP',
        latencyMs: 350,
      ),
    ];

    test('copilot races proton and home in top tier', () {
      final plan = planServiceGroups(defaultServiceGroups(), exits);
      final copilot = plan.byId('copilot')!;
      expect(copilot.members.first.kind, ExitKind.proton);
      expect(copilot.members[1].kind, ExitKind.home);
      expect(copilot.missingPreferred, isEmpty);
    });

    test('gemini region filter keeps proton/home, drops JP sub', () {
      final plan = planServiceGroups(defaultServiceGroups(), exits);
      final gemini = plan.byId('gemini')!;
      final tags = gemini.members.map((m) => m.tag).toList();
      expect(tags, contains('proton-nl'));
      expect(tags, contains('home-1'));
      expect(tags, contains('us-slow'));
      expect(tags, isNot(contains('jp-fast')));
    });

    test('streaming groups race all exits incl eporner', () {
      final plan = planServiceGroups(defaultServiceGroups(), exits);
      for (final id in ['youtube', 'pornhub', 'eporner']) {
        final group = plan.byId(id)!;
        expect(group.group.streaming, isTrue);
        expect(group.members.length, exits.length);
        expect(group.rulesJson().first['outbound'], 'svc-$id');
      }
    });

    test('empty pool generates no group (no fake green)', () {
      final plan = planServiceGroups(defaultServiceGroups(), const []);
      expect(plan.groups, isEmpty);
      expect(plan.skipped.keys, contains('youtube'));
    });

    test('region relaxed is flagged, manual exit kept', () {
      final groups = defaultServiceGroups();
      groups.firstWhere((g) => g.id == 'mewatch').manualExitTag = 'jp-fast';
      final plan = planServiceGroups(groups, [sub('jp-fast', 'JP', 219)]);
      final mewatch = plan.byId('mewatch')!;
      expect(mewatch.regionRelaxed, isTrue);
      expect(mewatch.defaultTag, 'jp-fast');
      final copilot = plan.byId('copilot')!;
      expect(copilot.missingPreferred, containsAll(['proton', 'home']));
    });

    test('deleted builtin does not resurrect via json roundtrip', () {
      final groups = defaultServiceGroups()
        ..removeWhere((g) => g.id == 'mewatch');
      final restored = groups
          .map((g) => ServiceGroup.fromJson(g.toJson())!)
          .toList();
      expect(restored.any((g) => g.id == 'mewatch'), isFalse);
      expect(restored.length, groups.length);
    });
  });

  group('urltest subset', () {
    test('caps at 40, keeps current and region reps', () {
      final exits = [
        for (var i = 0; i < 200; i++)
          sub('n$i', i.isEven ? 'JP' : 'US', 100 + i),
      ];
      final members = pickUrltestMembers(exits, currentTag: 'n199');
      expect(members.length, 40);
      expect(members.first, 'n199');
      expect(members, contains('n0'));
      expect(members, contains('n1'));
    });
  });

  group('scoring', () {
    final youtube = defaultServiceGroups().firstWhere((g) => g.id == 'youtube');
    test('bandwidth beats latency for streaming', () {
      final ranked = rankScores(youtube, const [
        ExitScore(
          tag: 'fast-lowbw',
          kind: ExitKind.subscription,
          latencyMs: 219,
          bandwidthMbps: 5,
        ),
        ExitScore(
          tag: 'slow-highbw',
          kind: ExitKind.subscription,
          latencyMs: 350,
          bandwidthMbps: 40,
        ),
      ]);
      expect(ranked.first.tag, 'slow-highbw');
    });

    test('4K-good current is sticky', () {
      final decision = decideGroupSwitch(
        group: youtube,
        currentTag: 'cur',
        scores: const [
          ExitScore(
            tag: 'cur',
            kind: ExitKind.subscription,
            latencyMs: 300,
            bandwidthMbps: 30,
          ),
          ExitScore(
            tag: 'better',
            kind: ExitKind.subscription,
            latencyMs: 150,
            bandwidthMbps: 45, // <1.8x current: sticky wins
          ),
        ],
      );
      expect(decision.shouldSwitch, isFalse);
    });

    test('collapse switches, cooldown blocks, death exempt', () {
      const scores = [
        ExitScore(
          tag: 'cur',
          kind: ExitKind.subscription,
          latencyMs: 300,
          bandwidthMbps: 4,
        ),
        ExitScore(
          tag: 'better',
          kind: ExitKind.subscription,
          latencyMs: 200,
          bandwidthMbps: 40,
        ),
      ];
      expect(
        decideGroupSwitch(
          group: youtube,
          currentTag: 'cur',
          scores: scores,
          playingThroughputMbps: 3,
        ).shouldSwitch,
        isTrue,
      );
      expect(
        decideGroupSwitch(
          group: youtube,
          currentTag: 'cur',
          scores: scores,
          cooldownActive: true,
          playingThroughputMbps: 3,
        ).shouldSwitch,
        isFalse,
      );
      expect(
        decideGroupSwitch(
          group: youtube,
          currentTag: 'cur',
          scores: const [
            ExitScore(tag: 'cur', kind: ExitKind.subscription),
            ExitScore(
              tag: 'better',
              kind: ExitKind.subscription,
              latencyMs: 200,
            ),
          ],
          cooldownActive: true,
        ).targetTag,
        'better',
      );
    });

    test('manual test applies fastest immediately', () {
      final copilot = defaultServiceGroups().first;
      final decision = decideGroupSwitch(
        group: copilot,
        currentTag: 'us-slow',
        scores: const [
          ExitScore(
            tag: 'us-slow',
            kind: ExitKind.subscription,
            latencyMs: 548,
          ),
          ExitScore(
            tag: 'jp-fast',
            kind: ExitKind.subscription,
            latencyMs: 219,
          ),
        ],
        afterManualTest: true,
      );
      expect(decision.targetTag, 'jp-fast');
    });

    test('manual group exit respected until death', () {
      final copilot = defaultServiceGroups().first..manualExitTag = 'home-1';
      const alive = [
        ExitScore(tag: 'home-1', kind: ExitKind.home, latencyMs: 900),
        ExitScore(tag: 'proton-nl', kind: ExitKind.proton, latencyMs: 200),
      ];
      expect(
        decideGroupSwitch(
          group: copilot,
          currentTag: 'home-1',
          scores: alive,
        ).shouldSwitch,
        isFalse,
      );
      final dead = decideGroupSwitch(
        group: copilot,
        currentTag: 'home-1',
        scores: const [
          ExitScore(tag: 'home-1', kind: ExitKind.home),
          ExitScore(tag: 'proton-nl', kind: ExitKind.proton, latencyMs: 200),
        ],
      );
      expect(dead.targetTag, 'proton-nl');
      expect(dead.notify, isTrue);
    });
  });

  group('probe budget', () {
    test('latency concurrency cap and playing pause', () {
      final budget = ProbeBudget(maxLatencyConcurrency: 6);
      for (var i = 0; i < 6; i++) {
        expect(budget.tryAcquireLatency(playing: false), isTrue);
      }
      expect(budget.tryAcquireLatency(playing: false), isFalse);
      budget.releaseLatency();
      expect(budget.tryAcquireLatency(playing: true), isFalse);
      expect(budget.tryAcquireLatency(playing: false), isTrue);
    });

    test('bandwidth single, repeat guard, playing pause', () {
      final budget = ProbeBudget();
      final now = DateTime(2027, 1, 2, 12);
      expect(budget.tryAcquireBandwidth('a', playing: true, now: now), isFalse);
      expect(budget.tryAcquireBandwidth('a', playing: false, now: now), isTrue);
      expect(
        budget.tryAcquireBandwidth('b', playing: false, now: now),
        isFalse,
      );
      budget.releaseBandwidth();
      // Failure does NOT burn the repeat guard (regression: groups
      // stuck on 未测带宽 after one failed probe).
      expect(
        budget.tryAcquireBandwidth(
          'a',
          playing: false,
          now: now.add(const Duration(minutes: 10)),
        ),
        isTrue,
      );
      budget.releaseBandwidth();
      budget.markBandwidthSuccess('a', now);
      expect(
        budget.tryAcquireBandwidth(
          'a',
          playing: false,
          now: now.add(const Duration(minutes: 10)),
        ),
        isFalse,
      );
      // Manual force bypasses guard + playing pause.
      expect(
        budget.tryAcquireBandwidth(
          'a',
          playing: true,
          now: now.add(const Duration(minutes: 10)),
          force: true,
        ),
        isTrue,
      );
      budget.releaseBandwidth();
      expect(
        budget.tryAcquireBandwidth(
          'a',
          playing: false,
          now: now.add(const Duration(minutes: 31)),
        ),
        isTrue,
      );
      expect(ProbeBudget.bandwidthCapBytes, lessThanOrEqualTo(4 * 1024 * 1024));
    });
  });

  group('composite score + status truth (2027-01-02 real device)', () {
    ServiceGroup copilot() =>
        defaultServiceGroups().firstWhere((g) => g.id == 'copilot');
    ServiceGroup youtube() =>
        defaultServiceGroups().firstWhere((g) => g.id == 'youtube');

    test('662ms current is replaced by steadier 200ms candidate', () {
      final decision = decideGroupSwitch(
        group: youtube(),
        currentTag: 'slow',
        scores: const [
          ExitScore(
            tag: 'slow',
            kind: ExitKind.subscription,
            latencyMs: 662,
            successes: 1,
            failures: 2,
          ),
          ExitScore(
            tag: 'fast',
            kind: ExitKind.subscription,
            latencyMs: 200,
            bandwidthMbps: 30,
            successes: 5,
          ),
        ],
        cooldownActive: true, // clear degradation exempt from cooldown
      );
      expect(decision.shouldSwitch, isTrue);
      expect(decision.targetTag, 'fast');
    });

    test('flaky 90ms loses to steady 250ms on composite cost', () {
      final ranked = rankScores(copilot(), const [
        ExitScore(
          tag: 'flaky',
          kind: ExitKind.home,
          latencyMs: 90,
          failures: 4,
          successes: 1,
        ),
        ExitScore(
          tag: 'steady',
          kind: ExitKind.home,
          latencyMs: 250,
          successes: 9,
        ),
      ]);
      expect(ranked.first.tag, 'steady');
    });

    test('home verified + Proton missing = ok, not red', () {
      final eval = evaluateGroupStatus(currentAlive: true, streaming: false);
      expect(eval.ok, isTrue);
      expect(eval.warn, isFalse);
    });

    test('dead/unverified current = not ok; streaming unknown bw warns', () {
      expect(
        evaluateGroupStatus(currentAlive: false, streaming: false).ok,
        isFalse,
      );
      final streaming = evaluateGroupStatus(
        currentAlive: true,
        streaming: true,
      );
      expect(streaming.ok, isTrue);
      expect(streaming.warn, isTrue);
      final good = evaluateGroupStatus(
        currentAlive: true,
        streaming: true,
        bandwidthMbps: 40,
      );
      expect(good.ok, isTrue);
      expect(good.warn, isFalse);
    });

    test('slow WARP WireGuard demoted below measured subscription', () {
      final ranked = rankScores(youtube(), const [
        ExitScore(
          tag: 'warp-team',
          kind: ExitKind.warpTeam,
          latencyMs: 120,
          bandwidthMbps: 9,
          successes: 5,
        ),
        ExitScore(
          tag: 'sub-fast',
          kind: ExitKind.subscription,
          latencyMs: 210,
          bandwidthMbps: 62,
          successes: 5,
        ),
      ]);
      expect(ranked.first.tag, 'sub-fast');
    });

    test('measured subscription beats unmeasured low-latency WARP', () {
      final ranked = rankScores(youtube(), const [
        ExitScore(tag: 'warp-free', kind: ExitKind.warpFree, latencyMs: 90),
        ExitScore(
          tag: 'sub',
          kind: ExitKind.subscription,
          latencyMs: 240,
          bandwidthMbps: 45,
          successes: 3,
        ),
      ]);
      expect(ranked.first.tag, 'sub');
    });

    test('MASQUE in YouTube members, unmeasured never default', () {
      final plan = planServiceGroups(defaultServiceGroups(), [
        sub('jp-fast', 'JP', 219),
        const ExitCandidate(
          tag: 'warp-masque',
          kind: ExitKind.warpMasque,
          label: 'MASQUE（团队）',
        ),
        const ExitCandidate(
          tag: 'home-1',
          kind: ExitKind.home,
          label: '家宽JP-1',
          region: 'JP',
          latencyMs: 350,
        ),
      ]);
      final youtubePlan = plan.byId('youtube')!;
      // Manually selectable for video...
      expect(youtubePlan.members.map((m) => m.tag), contains('warp-masque'));
      // ...but unmeasured MASQUE does not squat as default.
      expect(youtubePlan.defaultTag, 'jp-fast');
      // Copilot still home-first (MASQUE is warp-tier fallback).
      final copilot = plan.byId('copilot')!;
      expect(copilot.members.first.tag, 'home-1');
      expect(copilot.defaultTag, 'home-1');
    });

    test('slow measured MASQUE demoted below subscription fast path', () {
      final ranked = rankScores(youtube(), const [
        ExitScore(
          tag: 'warp-masque',
          kind: ExitKind.warpMasque,
          latencyMs: 140,
          bandwidthMbps: 11,
          successes: 5,
        ),
        ExitScore(
          tag: 'sub-fast',
          kind: ExitKind.subscription,
          latencyMs: 210,
          bandwidthMbps: 62,
          successes: 5,
        ),
      ]);
      expect(ranked.first.tag, 'sub-fast');
      // And it does not steal the group from a good current sub.
      final decision = decideGroupSwitch(
        group: youtube(),
        currentTag: 'sub-fast',
        scores: const [
          ExitScore(
            tag: 'warp-masque',
            kind: ExitKind.warpMasque,
            latencyMs: 140,
            bandwidthMbps: 11,
            successes: 5,
          ),
          ExitScore(
            tag: 'sub-fast',
            kind: ExitKind.subscription,
            latencyMs: 210,
            bandwidthMbps: 62,
            successes: 5,
          ),
        ],
      );
      expect(decision.shouldSwitch, isFalse);
    });

    test('fast measured MASQUE wins YouTube race', () {
      final decision = decideGroupSwitch(
        group: youtube(),
        currentTag: 'sub',
        scores: const [
          ExitScore(
            tag: 'warp-masque',
            kind: ExitKind.warpMasque,
            latencyMs: 160,
            bandwidthMbps: 78,
            successes: 5,
          ),
          ExitScore(
            tag: 'sub',
            kind: ExitKind.subscription,
            latencyMs: 220,
            bandwidthMbps: 30,
            successes: 5,
          ),
        ],
      );
      expect(decision.shouldSwitch, isTrue);
      expect(decision.targetTag, 'warp-masque');
    });

    test('manual MASQUE pick is not overridden by auto race', () {
      final group = youtube()..manualExitTag = 'warp-masque';
      final decision = decideGroupSwitch(
        group: group,
        currentTag: 'warp-masque',
        scores: const [
          ExitScore(
            tag: 'warp-masque',
            kind: ExitKind.warpMasque,
            latencyMs: 300,
            bandwidthMbps: 20,
            successes: 3,
          ),
          ExitScore(
            tag: 'sub-fast',
            kind: ExitKind.subscription,
            latencyMs: 180,
            bandwidthMbps: 90,
            successes: 5,
          ),
        ],
      );
      expect(decision.shouldSwitch, isFalse);
      // Dead manual MASQUE falls back with a notice.
      final dead = decideGroupSwitch(
        group: group,
        currentTag: 'warp-masque',
        scores: const [
          ExitScore(tag: 'warp-masque', kind: ExitKind.warpMasque),
          ExitScore(
            tag: 'sub-fast',
            kind: ExitKind.subscription,
            latencyMs: 180,
            bandwidthMbps: 90,
            successes: 5,
          ),
        ],
      );
      expect(dead.shouldSwitch, isTrue);
      expect(dead.targetTag, 'sub-fast');
      expect(dead.notify, isTrue);
    });

    test('custom group (telegram) can manually pick MASQUE too', () {
      // User: 不光 YouTube，选谁走 MASQUE 就走 MASQUE — every
      // group, streaming or not, custom or builtin, lists MASQUE
      // as a manual exit and respects the pick.
      final telegram = ServiceGroup(
        id: 'custom-telegram',
        name: 'Telegram',
        domains: ['telegram.org', 't.me'],
        manualExitTag: 'warp-masque',
      );
      final plan = planServiceGroups(
        [...defaultServiceGroups(), telegram],
        [
          sub('jp-fast', 'JP', 219),
          const ExitCandidate(
            tag: 'warp-masque',
            kind: ExitKind.warpMasque,
            label: 'MASQUE（团队）',
          ),
          const ExitCandidate(
            tag: 'home-1',
            kind: ExitKind.home,
            label: '家宽JP-1',
            region: 'JP',
            latencyMs: 350,
          ),
        ],
      );
      for (final group in plan.groups) {
        expect(
          group.members.map((m) => m.tag),
          contains('warp-masque'),
          reason: '${group.group.id} must list MASQUE',
        );
      }
      final planned = plan.byId('custom-telegram')!;
      expect(planned.defaultTag, 'warp-masque');
      final decision = decideGroupSwitch(
        group: telegram,
        currentTag: 'warp-masque',
        scores: const [
          ExitScore(
            tag: 'warp-masque',
            kind: ExitKind.warpMasque,
            latencyMs: 400,
            successes: 2,
          ),
          ExitScore(
            tag: 'jp-fast',
            kind: ExitKind.subscription,
            latencyMs: 150,
            successes: 5,
          ),
        ],
      );
      expect(decision.shouldSwitch, isFalse);
    });

    test('4K-good current still yields to >1.8x faster measured exit', () {
      final decision = decideGroupSwitch(
        group: youtube(),
        currentTag: 'warp-team',
        scores: const [
          ExitScore(
            tag: 'warp-team',
            kind: ExitKind.warpTeam,
            latencyMs: 150,
            bandwidthMbps: 26,
            successes: 5,
          ),
          ExitScore(
            tag: 'sub-fast',
            kind: ExitKind.subscription,
            latencyMs: 210,
            bandwidthMbps: 62,
            successes: 5,
          ),
        ],
      );
      expect(decision.shouldSwitch, isTrue);
      expect(decision.targetTag, 'sub-fast');
    });
  });
  test('telegram builtin domains + DC ip ranges; empty custom filled', () {
    final tg = defaultServiceGroups().firstWhere((g) => g.id == 'telegram');
    expect(tg.domains, containsAll(['telegram.org', 't.me', 'telesco.pe']));
    expect(tg.ipCidrs, contains('149.154.160.0/20'));
    final empty = ServiceGroup(id: 'telegram', name: 'telegram');
    expect(fillEmptyTelegramGroup(empty), isTrue);
    expect(empty.domains, isNotEmpty);
    expect(empty.ipCidrs, isNotEmpty);
    final edited = ServiceGroup(id: 'telegram', name: 'telegram', domains: ['example.com']);
    expect(fillEmptyTelegramGroup(edited), isFalse);
    expect(edited.domains, ['example.com']);
    final round = ServiceGroup.fromJson(tg.toJson())!;
    expect(round.ipCidrs, tg.ipCidrs);
  });

}
