// Runtime engine for service groups + auto-select (the app-layer
// brain). Probes candidate subsets under a global budget, scores
// latency/bandwidth, and switches selectors via clash_api PUT —
// measured results actually move traffic, no core restart.
//
// * Streaming groups (YouTube/PornHub/Eporner): bandwidth-first,
//   sticky while 4K-good or playback throughput is healthy, probes
//   pause while playing/downloading so they never steal bandwidth.
// * Copilot/Gemini: Proton and home race in the top tier; status
//   shows which one actually serves the group right now.
// * Manual list test / resume refresh apply immediately (the old
//   behaviour only re-triggered a 600-member core urltest round).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:karing/app/local_services/vpn_service.dart';
import 'package:karing/app/modules/server_manager.dart';
import 'package:karing/app/modules/usque_manager.dart';
import 'package:karing/app/modules/setting_manager.dart';
import 'package:karing/app/utils/bandwidth_probe.dart';
import 'package:karing/app/utils/clash_api.dart';
import 'package:karing/app/utils/exit_pool.dart';
import 'package:karing/app/utils/log.dart';
import 'package:karing/app/utils/service_groups.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';

class GroupStatus {
  final ServiceGroup group;
  final String currentTag;
  final String currentLabel;
  final ExitKind? currentKind;
  final int? latencyMs;
  final double? bandwidthMbps;
  final String note;
  final bool ok;
  final bool warn;

  const GroupStatus({
    required this.group,
    required this.currentTag,
    required this.currentLabel,
    required this.currentKind,
    required this.latencyMs,
    required this.bandwidthMbps,
    required this.note,
    required this.ok,
    required this.warn,
  });
}

class _ScoreState {
  double? latencyEma;
  double? bandwidthEma;
  int failures = 0;
  int successes = 0;
  DateTime? measuredAt;
}

class ServiceGroupEngine {
  ServiceGroupEngine._();

  static final ProbeBudget _budget = ProbeBudget(maxLatencyConcurrency: 6);
  static final Map<String, _ScoreState> _scores = {};
  static final Map<String, String> _currentPick = {};
  static final Map<String, DateTime> _lastSwitchAt = {};
  static final Map<String, String> _lastSwitchReason = {};
  static bool _running = false;
  static Timer? _autoTimer;
  static int _collapseSamples = 0;
  static final Map<String, String> _bandwidthError = {};
  static String _progress = '';

  /// Live progress for the service page ("正在测 YouTube 带宽…").
  static String get progress => _progress;
  static void Function(String message)? onProgress;
  static void _setProgress(String message) {
    _progress = message;
    onProgress?.call(message);
  }

  /// Called after exit-pool changes that need a config reload
  /// (home slot replaced). Home screen registers the reload.
  static Future<void> Function(String reason)? onReloadNeeded;

  /// User-visible notice (manual exit died, home replaced...).
  static void Function(String message)? onNotice;

  static ProbeBudget get budget => _budget;
  static String? lastSwitchReason(String groupId) => _lastSwitchReason[groupId];

  static void resetForTest() {
    _bandwidthError.clear();
    _progress = '';
    _scores.clear();
    _currentPick.clear();
    _lastSwitchAt.clear();
    _lastSwitchReason.clear();
    _running = false;
  }

  // --- playing detection -------------------------------------------------
  static int? _lastDownloadTotal;
  static DateTime? _lastStatsAt;
  static double _throughputMbps = 0;

  /// Sample /connections totals; >1Mbps sustained = playing.
  static Future<double> sampleThroughputMbps() async {
    final setting = SettingManager.getConfig();
    final result = await ClashApi.getConnectionsStats(
      setting.proxy.controlPort,
    );
    if (result.error != null || result.data == null) return _throughputMbps;
    final now = DateTime.now();
    final total = result.data!.downloadTotal;
    if (_lastDownloadTotal != null && _lastStatsAt != null) {
      final seconds = now.difference(_lastStatsAt!).inMilliseconds / 1000;
      if (seconds > 0.5) {
        final mbps = (total - _lastDownloadTotal!) * 8 / seconds / 1e6;
        _throughputMbps = mbps < 0 ? 0 : mbps;
      }
    }
    _lastDownloadTotal = total;
    _lastStatsAt = now;
    return _throughputMbps;
  }

  static bool get _playing => _throughputMbps > 1;

  // --- score bookkeeping ---------------------------------------------------
  static void _recordLatency(String tag, int? ms) {
    final state = _scores.putIfAbsent(tag, _ScoreState.new);
    state.measuredAt = DateTime.now();
    if (ms == null) {
      state.failures++;
    } else {
      // Keep failure history (success rate), decayed by success —
      // resetting to 0 made a flaky node look pristine after one
      // lucky probe.
      state.successes++;
      if (state.failures > 0) state.failures--;
      state.latencyEma = ema(state.latencyEma, ms.toDouble());
    }
  }

  static void _recordBandwidth(String tag, double mbps) {
    final state = _scores.putIfAbsent(tag, _ScoreState.new);
    state.bandwidthEma = ema(state.bandwidthEma, mbps);
    _bandwidthError.remove(tag);
    _budget.markBandwidthSuccess(tag, DateTime.now());
    // Persist so restart keeps the measurement (was in-memory only,
    // every launch showed 未测带宽 again).
    final setting = SettingManager.getConfig();
    setting.exitBandwidthMbps[tag] = state.bandwidthEma!;
    setting.exitBandwidthAtMs[tag] = DateTime.now().millisecondsSinceEpoch;
    SettingManager.save();
  }

  static bool _persistedLoaded = false;
  static void _loadPersistedBandwidth() {
    if (_persistedLoaded) return;
    _persistedLoaded = true;
    final setting = SettingManager.getConfig();
    setting.exitBandwidthMbps.forEach((tag, mbps) {
      if (mbps > 0) {
        _scores.putIfAbsent(tag, _ScoreState.new).bandwidthEma = mbps;
      }
    });
  }

  static DateTime? bandwidthMeasuredAt(String tag) {
    final ms = SettingManager.getConfig().exitBandwidthAtMs[tag];
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  static ExitScore _scoreOf(ExitCandidate exit, {int? freshLatency}) {
    final state = _scores[exit.tag];
    final latency =
        freshLatency ??
        (state?.failures != null && state!.failures > 0 && freshLatency == null
            ? null
            : state?.latencyEma?.round() ?? exit.latencyMs);
    return ExitScore(
      tag: exit.tag,
      kind: exit.kind,
      latencyMs: latency,
      bandwidthMbps: state?.bandwidthEma,
      failures: state?.failures ?? 0,
      successes: state?.successes ?? 0,
    );
  }

  // --- probing -------------------------------------------------------------
  static Future<int?> _probeLatency(
    ExitCandidate exit,
    String targetUrl, {
    required bool force,
  }) async {
    if (!force && !_budget.tryAcquireLatency(playing: _playing)) {
      return _scores[exit.tag]?.latencyEma?.round();
    }
    try {
      final setting = SettingManager.getConfig();
      final result = await ClashApi.getDelay(
        setting.proxy.controlPort,
        exit.tag,
        8,
        targetUrl: targetUrl,
      );
      final ms = result.data == null ? null : int.tryParse(result.data!);
      _recordLatency(exit.tag, ms);
      return ms;
    } finally {
      if (!force) _budget.releaseLatency();
    }
  }

  /// Bandwidth probe for one streaming candidate: switch the group
  /// selector to it and download a LARGE fixed file through the
  /// mixed inbound (see bandwidth_probe.dart). Real-device root
  /// cause: fetching the service homepage yielded 42KB on
  /// PornHub/Eporner — not a measurement. Multiple large-file
  /// targets, small/dead target falls through to the next.
  static Future<double?> _probeBandwidth(
    ServicePlanGroup planGroup,
    ExitCandidate exit, {
    bool force = false,
  }) async {
    if (!_budget.tryAcquireBandwidth(
      exit.tag,
      playing: _playing,
      now: DateTime.now(),
      force: force,
    )) {
      return _scores[exit.tag]?.bandwidthEma;
    }
    try {
      final setting = SettingManager.getConfig();
      final error = await VPNService.switchSelector(
        planGroup.selectorTag,
        exit.tag,
        why: 'bandwidth probe',
      );
      if (error != null) {
        _bandwidthError[exit.tag] = '切换出口失败';
        return null;
      }
      _currentPick[planGroup.group.id] = exit.tag;
      _setProgress('正在测 ${planGroup.group.name} 带宽：${exit.label}…');
      final result = await measureBandwidth(
        proxyPort: setting.proxy.mixedRulePort,
        capBytes: ProbeBudget.bandwidthCapBytes,
        timeout: ProbeBudget.bandwidthTimeout,
      );
      if (!result.ok) {
        _bandwidthError[exit.tag] =
            '带宽测速失败（${result.bytes > 0 ? '只下载到 ${result.bytes ~/ 1024}KB' : '连接失败'}），稍后自动重试';
        _recordLatency(exit.tag, null);
        return null;
      }
      _recordBandwidth(exit.tag, result.mbps!);
      return result.mbps;
    } finally {
      _budget.releaseBandwidth();
    }
  }

  static List<ExitCandidate> _candidatesFor(
    ServicePlanGroup planGroup,
    String currentTag,
  ) {
    final members = planGroup.members;
    final limit = planGroup.group.streaming ? 12 : 10;
    final picked = <ExitCandidate>[];
    void add(ExitCandidate e) {
      if (picked.length < limit && !picked.any((p) => p.tag == e.tag)) {
        picked.add(e);
      }
    }

    for (final e in members.where((e) => e.tag == currentTag)) {
      add(e);
    }
    if (planGroup.group.streaming) {
      // REGRESSION GUARD (user: before home/Proton/WARP were added
      // it was fast): streaming defaults to subscription nodes only
      // — the previously-fast path. Special exits enter the race
      // ONLY if already measured faster than the best subscription
      // bandwidth, or if no subscription candidate exists. They
      // are not latency/bandwidth-probed in streaming rounds, so
      // they cannot steal probe bandwidth or slow selection.
      final subsOnly =
          members.where((e) => e.kind == ExitKind.subscription).toList()..sort(
            (a, b) => (_scoreOf(a).latencyMs ?? 1 << 30).compareTo(
              _scoreOf(b).latencyMs ?? 1 << 30,
            ),
          );
      // Reserve the MASQUE slot BEFORE subscription candidates
      // fill the cap, or it would never be measured at all.
      for (final e in members.where((e) => e.kind == ExitKind.warpMasque)) {
        add(e);
      }
      for (final e in subsOnly) {
        add(e);
      }
      final bestSubBw = subsOnly
          .map((e) => _scores[e.tag]?.bandwidthEma ?? 0)
          .fold<double>(0, (a, b) => a > b ? a : b);
      for (final e in members.where((e) => e.kind != ExitKind.subscription)) {
        // MASQUE always races in streaming groups (user: YouTube
        // picks MASQUE for video): it is ONE candidate, probed
        // under the same budget, and only wins with measured
        // bandwidth — slow/unmeasured MASQUE is demoted by
        // rankScores and never drags the subscription fast path.
        // Other special exits keep the regression guard above.
        if (e.kind == ExitKind.warpMasque) {
          add(e);
          continue;
        }
        final bw = _scores[e.tag]?.bandwidthEma;
        if (subsOnly.isEmpty || (bw != null && bw > bestSubBw)) add(e);
      }
      return picked;
    }
    // Special exits always get probed (few, and they are the point
    // of Copilot/Gemini); WARP's 36 endpoints race via a rotating
    // window of the first few + any with known latency.
    var warpCount = 0;
    for (final e in members) {
      if (e.kind == ExitKind.proton ||
          e.kind == ExitKind.home ||
          e.kind == ExitKind.warpMasque) {
        add(e);
      }
    }
    for (final e in members) {
      if (e.kind == ExitKind.warpFree || e.kind == ExitKind.warpTeam) {
        if (warpCount < 4 || _scores[e.tag]?.latencyEma != null) {
          add(e);
          warpCount++;
        }
      }
    }
    final subs = members.where((e) => e.kind == ExitKind.subscription).toList()
      ..sort(
        (a, b) => (_scoreOf(a).latencyMs ?? 1 << 30).compareTo(
          _scoreOf(b).latencyMs ?? 1 << 30,
        ),
      );
    for (final e in subs) {
      add(e);
    }
    return picked;
  }

  static Future<String> _currentPickOf(ServicePlanGroup planGroup) async {
    final known = _currentPick[planGroup.group.id];
    if (known != null) return known;
    final setting = SettingManager.getConfig();
    final result = await ClashApi.getCurrentServerForUrltest(
      planGroup.selectorTag,
      setting.proxy.controlPort,
    );
    final now = result.data?.now ?? '';
    final pick = now.isNotEmpty ? now : planGroup.defaultTag;
    _currentPick[planGroup.group.id] = pick;
    return pick;
  }

  /// Probe one group and apply the switch decision.
  static Future<void> refreshGroup(
    ServicePlanGroup planGroup, {
    bool afterManualTest = false,
    bool forceBandwidth = false,
  }) async {
    _loadPersistedBandwidth();
    final group = planGroup.group;
    final currentTag = await _currentPickOf(planGroup);
    final candidates = _candidatesFor(planGroup, currentTag);
    await sampleThroughputMbps();
    // Latency probes under the global budget (concurrency capped).
    final fresh = <String, int?>{};
    var next = 0;
    Future<void> worker() async {
      while (next < candidates.length) {
        final candidate = candidates[next++];
        fresh[candidate.tag] = await _probeLatency(
          candidate,
          group.probeUrl,
          force: candidate.tag == currentTag,
        );
      }
    }

    await Future.wait([for (var i = 0; i < 6; i++) worker()]);
    // Streaming: TRUE bandwidth race. Probe up to 6 exits with the
    // large-file download: current pick + latency leaders +
    // subscription leaders (bandwidth-measured first-class, not
    // latency-only) + one WARP representative. WARP WireGuard that
    // measures slow loses to measured subscription bandwidth and
    // is demoted — it never霸位 on latency alone. Automatic rounds
    // pause while playback is healthy; manual/collapse forces.
    if (group.streaming && (forceBandwidth || !_playing)) {
      final leaders = candidates.where((e) => fresh[e.tag] != null).toList()
        ..sort((a, b) => fresh[a.tag]!.compareTo(fresh[b.tag]!));
      final targets = <ExitCandidate>[];
      void addTarget(ExitCandidate e) {
        if (targets.length < 6 && !targets.contains(e)) targets.add(e);
      }

      for (final e in leaders.where((e) => e.tag == currentTag)) {
        addTarget(e);
      }
      for (final e
          in leaders.where((e) => e.kind == ExitKind.subscription).take(3)) {
        addTarget(e);
      }
      for (final e in leaders.take(3)) {
        addTarget(e);
      }
      // MASQUE gets a bandwidth slot every streaming race: that
      // measurement is what lets it win YouTube (or be demoted
      // when slow) instead of squatting on latency alone.
      for (final e in leaders.where((e) => e.kind == ExitKind.warpMasque)) {
        addTarget(e);
      }
      for (final e
          in leaders
              .where(
                (e) =>
                    e.kind == ExitKind.warpFree || e.kind == ExitKind.warpTeam,
              )
              .take(1)) {
        addTarget(e);
      }
      for (final e in leaders) {
        addTarget(e);
      }
      for (final leader in targets) {
        await _probeBandwidth(planGroup, leader, force: forceBandwidth);
      }
    }
    final scores = [
      for (final e in candidates) _scoreOf(e, freshLatency: fresh[e.tag]),
    ];
    final lastSwitch = _lastSwitchAt[group.id];
    final decision = decideGroupSwitch(
      group: group,
      currentTag: _currentPick[group.id] ?? currentTag,
      scores: scores,
      cooldownActive:
          lastSwitch != null &&
          DateTime.now().difference(lastSwitch) < kGroupSwitchCooldown,
      afterManualTest: afterManualTest,
      locked: SettingManager.getConfig().autoSelect.lockCurrentServer,
      playingThroughputMbps: _playing ? _throughputMbps : null,
    );
    Log.d('service-group ${group.id}: ${decision.reason}');
    if (decision.shouldSwitch && decision.targetTag != null) {
      final error = await VPNService.switchSelector(
        planGroup.selectorTag,
        decision.targetTag!,
        why: decision.reason,
      );
      if (error == null) {
        _currentPick[group.id] = decision.targetTag!;
        _lastSwitchAt[group.id] = DateTime.now();
        _lastSwitchReason[group.id] = decision.reason;
        if (decision.notify) onNotice?.call('${group.name}：${decision.reason}');
      }
    } else if (group.streaming && _currentPick[group.id] != currentTag) {
      // Bandwidth probes moved the selector; put it back.
      final restore = _currentPick[group.id]!;
      // Decision said keep, but "keep" refers to the pre-probe pick.
      if (restore != currentTag) {
        await VPNService.switchSelector(
          planGroup.selectorTag,
          currentTag,
          why: 'restore after bandwidth probe',
        );
        _currentPick[group.id] = currentTag;
      }
    }
    await _maybeReplaceDeadHomeSlots(scores);
  }

  /// Refresh every planned group (sequential groups, shared budget).
  static Future<void> refreshAll({
    bool afterManualTest = false,
    bool manual = false,
  }) async {
    if (_running) return;
    if (!await VPNService.getStarted()) return;
    final plan = VPNService.lastServicePlan;
    if (plan == null) return;
    _running = true;
    try {
      await verifyHomeSlots();
      for (final planGroup in plan.groups) {
        _setProgress('正在测 ${planGroup.group.name}…');
        await refreshGroup(
          planGroup,
          afterManualTest: afterManualTest || manual,
          forceBandwidth: manual,
        );
      }
      _setProgress('');
    } catch (e, stack) {
      Log.w('service-group refresh failed: $e $stack');
      _setProgress('');
    } finally {
      _running = false;
    }
  }

  // --- full automation (no manual tap needed) ------------------------------
  /// Start the automatic loop: shortly after connect (first tick
  /// ~20s in, then every 45s) streaming groups with unknown/stale
  /// (>30min) bandwidth get measured and re-picked; sustained
  /// playback collapse (<2Mbps twice) forces a re-measure + switch
  /// even while playing, because playback is already broken.
  /// Healthy playback is never disturbed (probes pause, sticky).
  static void startAutomation() {
    _autoTimer?.cancel();
    _autoTimer = Timer.periodic(const Duration(seconds: 45), (_) => autoTick());
    Future.delayed(const Duration(seconds: 20), autoTick);
  }

  static void stopAutomation() {
    _autoTimer?.cancel();
    _autoTimer = null;
  }

  static Future<void> autoTick() async {
    if (_running || !await VPNService.getStarted()) return;
    final plan = VPNService.lastServicePlan;
    if (plan == null) return;
    _loadPersistedBandwidth();
    await sampleThroughputMbps();
    // Collapse detection: traffic flowing but far below 4K needs.
    if (_throughputMbps > 0.05 && _throughputMbps < 2) {
      _collapseSamples++;
    } else {
      _collapseSamples = 0;
    }
    final collapsed = _collapseSamples >= 2;
    if (collapsed) _collapseSamples = 0;
    // Healthy 4K playback (>=20Mbps sustained): sticky, zero
    // probes this tick — never steal playback bandwidth or battery.
    if (!collapsed && _throughputMbps >= kStreamingGoodMbps) return;
    await verifyHomeSlots();
    for (final planGroup in plan.groups) {
      final currentTag = await _currentPickOf(planGroup);
      if (!planGroup.group.streaming) {
        // Copilot/Gemini etc.: current exit dead or never verified
        // -> refresh now so the card reflects reality and the group
        // moves to a verified exit without a manual tap.
        final state = _scores[currentTag];
        final unknownOrDead =
            state == null || state.latencyEma == null || state.failures >= 2;
        if (unknownOrDead && !_playing) {
          await refreshGroup(planGroup);
        }
        continue;
      }
      final measuredAt = bandwidthMeasuredAt(currentTag);
      final stale =
          measuredAt == null ||
          DateTime.now().difference(measuredAt) > const Duration(minutes: 30);
      final unknown = _scores[currentTag]?.bandwidthEma == null;
      if (collapsed) {
        await refreshGroup(planGroup, forceBandwidth: true);
      } else if ((unknown || stale) && !_playing) {
        await refreshGroup(planGroup);
      }
    }
  }

  /// Manual list test finished: apply measured latencies NOW.
  /// Auto final switches to the fastest measured subscription node;
  /// each service group re-decides from the same measurements.
  static Future<void> applyAfterManualTest() async {
    if (!await VPNService.getStarted()) return;
    final setting = SettingManager.getConfig();
    if (setting.autoSelect.lockCurrentServer) return;
    // Feed list measurements into the score book.
    for (final item in ServerManager.getConfig().items) {
      if (!item.enable) continue;
      for (final server in item.servers) {
        final ms = int.tryParse(server.latency);
        if (ms != null) _recordLatency(server.tag, ms);
      }
    }
    final current = VPNService.getCurrent();
    final isAuto =
        current.groupid == ServerManager.getUrltestGroupId() ||
        current.type == kOutboundTypeUrltest;
    if (isAuto) {
      ExitCandidate? best;
      for (final exit in VPNService.lastExits) {
        if (exit.kind != ExitKind.subscription) continue;
        final ms = _scores[exit.tag]?.latencyEma;
        if (ms == null) continue;
        if (best == null ||
            ms < (_scores[best.tag]?.latencyEma ?? double.infinity)) {
          best = exit;
        }
      }
      if (best != null) {
        final error = await VPNService.switchToTag(
          best.tag,
          why: 'manual test: fastest measured',
        );
        if (error == null) {
          ServerManager.getUse().selectDefault = best.tag;
          ServerManager.saveUse();
          onNotice?.call(
            '测速完成，自动选择已切换到最快节点 ${best.label}'
            '（${_scores[best.tag]!.latencyEma!.round()}ms）',
          );
        }
      }
    }
    await refreshAll(afterManualTest: true);
  }

  /// Periodic health check: probe only each group's current pick;
  /// a dead/degraded pick triggers a full group refresh. Pauses
  /// while playing (probes must not steal playback bandwidth).
  static Future<void> refreshCurrentPicks() async {
    if (_running || !await VPNService.getStarted()) return;
    final plan = VPNService.lastServicePlan;
    if (plan == null) return;
    await sampleThroughputMbps();
    if (_playing) return;
    for (final planGroup in plan.groups) {
      final currentTag = await _currentPickOf(planGroup);
      ExitCandidate? current;
      for (final m in planGroup.members) {
        if (m.tag == currentTag) current = m;
      }
      if (current == null) continue;
      final ms = await _probeLatency(
        current,
        planGroup.group.probeUrl,
        force: true,
      );
      final bwUnknown =
          planGroup.group.streaming &&
          _scores[currentTag]?.bandwidthEma == null;
      if (ms == null || ms > kDegradedLatencyMs || bwUnknown) {
        await refreshGroup(planGroup);
      }
    }
  }

  /// Status snapshot for the home card / service page. Current exit
  /// label always names the kind (Proton vs 家宽 vs WARP...).
  static Future<List<GroupStatus>> statuses() async {
    _loadPersistedBandwidth();
    final setting = SettingManager.getConfig();
    final plan = VPNService.lastServicePlan;
    final result = <GroupStatus>[];
    for (final group in setting.serviceGroups) {
      if (!group.enabled) continue;
      final planGroup = plan?.byId(group.id);
      if (planGroup == null) {
        result.add(
          GroupStatus(
            group: group,
            currentTag: '',
            currentLabel: '自动选择',
            currentKind: null,
            latencyMs: null,
            bandwidthMbps: null,
            note: plan?.skipped[group.id] ?? '未连接或无可用出口，已回退自动选择',
            ok: false,
            warn: true,
          ),
        );
        continue;
      }
      final currentTag = await _currentPickOf(planGroup);
      ExitCandidate? current;
      for (final m in planGroup.members) {
        if (m.tag == currentTag) current = m;
      }
      final score = current == null ? null : _scoreOf(current);
      final notes = <String>[
        if (planGroup.regionRelaxed) '无${group.region}出口，已用其他地区',
        for (final missing in planGroup.missingPreferred)
          '${missing == 'proton'
              ? 'Proton'
              : missing == 'home'
              ? '家宽'
              : missing}未接入',
        if (group.manualExitTag.isNotEmpty) '手动选择',
        if (group.streaming &&
            score?.bandwidthMbps != null &&
            score!.bandwidthMbps! < kStreamingGoodMbps)
          '当前约 ${score.bandwidthMbps!.toStringAsFixed(0)}Mbps，4K 可能不稳',
        if (score == null || !score.alive) '当前出口未验证，自动检测中…',
        if (group.streaming && score?.bandwidthMbps == null)
          _bandwidthError[currentTag] ?? '带宽自动测速中…',
        if (setting.exitPool.masqueEnabled &&
            !UsqueManager.instance.running &&
            !planGroup.members.any((m) => m.kind == ExitKind.warpMasque))
          'MASQUE 未运行，已退回其他出口',
      ];
      final eval = evaluateGroupStatus(
        currentAlive: score?.alive ?? false,
        streaming: group.streaming,
        bandwidthMbps: score?.bandwidthMbps,
        regionRelaxed: planGroup.regionRelaxed,
      );
      result.add(
        GroupStatus(
          group: group,
          currentTag: currentTag,
          currentLabel: current?.label ?? currentTag,
          currentKind: current?.kind,
          latencyMs: score?.latencyMs,
          bandwidthMbps: score?.bandwidthMbps,
          note: notes.join(' · '),
          ok: eval.ok,
          warn: eval.warn,
        ),
      );
    }
    return result;
  }

  // --- home exits ----------------------------------------------------------
  static Future<String> _fetchText(String url) async {
    final setting = SettingManager.getConfig();
    final started = await VPNService.getStarted();
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    if (started) {
      client.findProxy = (uri) =>
          'PROXY 127.0.0.1:${setting.proxy.mixedRulePort}';
    }
    try {
      final request = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 20));
      request.headers.set(HttpHeaders.userAgentHeader, 'EasyLink/0.0.1');
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if (response.statusCode != 200) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      return await response.transform(utf8.decoder).join();
    } finally {
      client.close(force: true);
    }
  }

  /// Fetch VPNGate and (re)fill home slots. Alive slots keep their
  /// proven volunteer; dead/empty slots get fresh ones.
  static Future<String?> refreshHomeExits({bool keepAlive = true}) async {
    Object? lastError;
    for (final source in homeExitSources) {
      try {
        final csv = await _fetchText(source);
        final setting = SettingManager.getConfig();
        final pool = setting.exitPool;
        final alive = keepAlive
            ? pool.homeSlots
                  .where((s) => s.failures < 3 && s.latencyMs != null)
                  .toList()
            : <HomeExitSlot>[];
        final fresh = homeExitSlotsFromCsv(
          csv,
          count: 8,
          excludeServers: alive.map((s) => s.server).toSet(),
        );
        if (fresh.isEmpty && alive.isEmpty) {
          lastError = 'VPNGate 列表里没有可用家宽志愿者';
          continue;
        }
        final slots = <HomeExitSlot>[];
        var freshIndex = 0;
        for (var i = 1; i <= 8; i++) {
          final tag = 'home-$i';
          final kept = alive.where((s) => s.tag == tag);
          if (kept.isNotEmpty) {
            slots.add(kept.first);
          } else if (freshIndex < fresh.length) {
            final slot = fresh[freshIndex++];
            slots.add(
              HomeExitSlot(
                tag: tag,
                country: slot.country,
                server: slot.server,
                endpoint: {...slot.endpoint, 'tag': tag},
              ),
            );
          }
        }
        pool.homeSlots = slots;
        pool.homeEnabled = true;
        await SettingManager.save();
        return null;
      } catch (e) {
        lastError = e;
      }
    }
    return '家宽列表拉取失败: $lastError';
  }

  /// Real handshake verification for home slots: probe each slot
  /// against a neutral generate_204 through its OpenVPN endpoint
  /// (clash_api delay dials the endpoint itself). Only verified
  /// slots keep latency/failures=0; dead slots accumulate failures
  /// and get replaced. Group-site probes (Copilot etc.) no longer
  /// count as home death — a site block is not a dead volunteer.
  static DateTime? _lastHomeVerifyAt;

  static Future<void> verifyHomeSlots({bool force = false}) async {
    if (!await VPNService.getStarted()) return;
    final last = _lastHomeVerifyAt;
    // Hard 5-minute floor: probe traffic must not compete with
    // playback; unknown slots wait for the next window.
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 5)) {
      return;
    }
    _lastHomeVerifyAt = DateTime.now();
    final setting = SettingManager.getConfig();
    final pool = setting.exitPool;
    if (!pool.homeEnabled || pool.homeSlots.isEmpty) return;
    var changed = false;
    for (final slot in pool.homeSlots) {
      final exit = ExitCandidate(
        tag: slot.tag,
        kind: ExitKind.home,
        label: slot.label,
        region: slot.country,
      );
      final ms = await _probeLatency(
        exit,
        'https://www.gstatic.com/generate_204',
        force: true,
      );
      if (ms != null) {
        if (slot.latencyMs != ms || slot.failures != 0) changed = true;
        slot.latencyMs = ms;
        slot.failures = 0;
      } else {
        slot.failures++;
        slot.latencyMs = null;
        changed = true;
      }
    }
    if (changed) await SettingManager.save();
    if (pool.homeSlots.any((s) => s.failures >= 3)) {
      final error = await refreshHomeExits();
      if (error == null) {
        onNotice?.call('家宽死槽已自动更换志愿者');
        await onReloadNeeded?.call('home slot replaced');
      } else {
        Log.w('home slot refresh failed: $error');
      }
    }
  }

  static Future<void> _maybeReplaceDeadHomeSlots(List<ExitScore> scores) async {
    final setting = SettingManager.getConfig();
    final pool = setting.exitPool;
    if (!pool.homeEnabled || pool.homeSlots.isEmpty) return;
    // Alive group probes refresh slot latency; failures are only
    // counted by verifyHomeSlots (neutral handshake target).
    var changed = false;
    for (final slot in pool.homeSlots) {
      final score = scores.where((s) => s.tag == slot.tag);
      if (score.isEmpty || !score.first.alive) continue;
      if (slot.latencyMs != score.first.latencyMs || slot.failures != 0) {
        slot.failures = 0;
        slot.latencyMs = score.first.latencyMs;
        changed = true;
      }
    }
    if (changed) await SettingManager.save();
  }

  // --- WARP / Proton actions -------------------------------------------------
  static WarpHttp _warpHttp() {
    return (method, url, headers, body) async {
      final setting = SettingManager.getConfig();
      final started = await VPNService.getStarted();
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15);
      if (started) {
        client.findProxy = (uri) =>
            'PROXY 127.0.0.1:${setting.proxy.mixedRulePort}';
      }
      try {
        final request = await client
            .openUrl(method, Uri.parse(url))
            .timeout(const Duration(seconds: 20));
        headers.forEach(request.headers.set);
        if (body != null) request.write(body);
        final response = await request.close().timeout(
          const Duration(seconds: 20),
        );
        final text = await response.transform(utf8.decoder).join();
        return (status: response.statusCode, body: text);
      } finally {
        client.close(force: true);
      }
    };
  }

  static Future<String?> registerFreeWarp() async {
    try {
      final device = await registerFreeWarpDevice(_warpHttp());
      final pool = SettingManager.getConfig().exitPool;
      pool.warpFree = device;
      pool.warpFreeEnabled = true;
      await SettingManager.save();
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  static Future<String?> registerTeamWarp(String jwt, String team) async {
    try {
      final device = await registerTeamWarpDevice(_warpHttp(), jwt: jwt);
      final pool = SettingManager.getConfig().exitPool;
      pool.warpTeam = device;
      pool.warpTeamEnabled = true;
      if (team.isNotEmpty) pool.warpTeamName = team;
      await SettingManager.save();
      // Same enrollment JWT also registers the MASQUE (usque) team
      // config while it is still fresh (~60s). Best-effort: WG team
      // success is not undone if MASQUE registration fails; the
      // MASQUE card has its own team-login button for a fresh JWT.
      if (!pool.masqueTeamRegistered) {
        final masqueError = await registerTeamMasque(jwt);
        if (masqueError != null) {
          onNotice?.call('团队 WARP 已登录；MASQUE 团队注册未完成：$masqueError');
        }
      }
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  // --- MASQUE (usque) actions ------------------------------------------------
  /// Free MASQUE registration; already-registered is a no-op.
  static Future<String?> registerFreeMasque() async {
    final error = await UsqueManager.instance.register(team: false);
    if (error != null) return error;
    final pool = SettingManager.getConfig().exitPool;
    pool.masqueFreeRegistered = true;
    pool.masqueEnabled = true;
    if (!pool.masqueTeamRegistered) pool.masqueUseTeam = false;
    await SettingManager.save();
    return null;
  }

  /// Team MASQUE registration with the enrollment JWT from the
  /// existing team-login flow (WebView redirect / paste fallback).
  static Future<String?> registerTeamMasque(String jwt) async {
    final error = await UsqueManager.instance.register(team: true, jwt: jwt);
    if (error != null) return error;
    final pool = SettingManager.getConfig().exitPool;
    pool.masqueTeamRegistered = true;
    pool.masqueEnabled = true;
    pool.masqueUseTeam = true;
    await SettingManager.save();
    return null;
  }
}
