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
import 'package:karing/app/modules/setting_manager.dart';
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

  /// Called after exit-pool changes that need a config reload
  /// (home slot replaced). Home screen registers the reload.
  static Future<void> Function(String reason)? onReloadNeeded;

  /// User-visible notice (manual exit died, home replaced...).
  static void Function(String message)? onNotice;

  static ProbeBudget get budget => _budget;
  static String? lastSwitchReason(String groupId) => _lastSwitchReason[groupId];

  static void resetForTest() {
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
      state.failures = 0;
      state.latencyEma = ema(state.latencyEma, ms.toDouble());
    }
  }

  static void _recordBandwidth(String tag, double mbps) {
    final state = _scores.putIfAbsent(tag, _ScoreState.new);
    state.bandwidthEma = ema(state.bandwidthEma, mbps);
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
  /// selector to it, download the service page through the mixed
  /// inbound (capped 3MB / 3s), restore happens in the caller via
  /// the switch decision. Globally single, 30min repeat guard,
  /// never while playing.
  static Future<double?> _probeBandwidth(
    ServicePlanGroup planGroup,
    ExitCandidate exit,
  ) async {
    if (!_budget.tryAcquireBandwidth(
      exit.tag,
      playing: _playing,
      now: DateTime.now(),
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
      if (error != null) return null;
      _currentPick[planGroup.group.id] = exit.tag;
      final client = HttpClient()
        ..connectionTimeout = ProbeBudget.bandwidthTimeout
        ..findProxy = (uri) => 'PROXY 127.0.0.1:${setting.proxy.mixedRulePort}';
      final started = DateTime.now();
      var bytes = 0;
      try {
        final request = await client
            .getUrl(Uri.parse(planGroup.group.probeUrl))
            .timeout(ProbeBudget.bandwidthTimeout);
        request.headers.set(HttpHeaders.userAgentHeader, 'EasyLink/0.0.1');
        final response = await request.close().timeout(
          ProbeBudget.bandwidthTimeout,
        );
        await for (final chunk in response.timeout(
          ProbeBudget.bandwidthTimeout,
        )) {
          bytes += chunk.length;
          if (bytes >= ProbeBudget.bandwidthCapBytes) break;
          if (DateTime.now().difference(started) >
              ProbeBudget.bandwidthTimeout) {
            break;
          }
        }
      } catch (_) {
        // Partial download still estimates throughput when enough
        // bytes arrived; otherwise no bandwidth claim.
      } finally {
        client.close(force: true);
      }
      final seconds = DateTime.now().difference(started).inMilliseconds / 1000;
      if (bytes < 256 * 1024 || seconds <= 0) return null;
      final mbps = bytes * 8 / seconds / 1e6;
      _recordBandwidth(exit.tag, mbps);
      return mbps;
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
    // Special exits always get probed (few, and they are the point
    // of Copilot/Gemini); WARP's 36 endpoints race via a rotating
    // window of the first few + any with known latency.
    var warpCount = 0;
    for (final e in members) {
      if (e.kind == ExitKind.proton || e.kind == ExitKind.home) add(e);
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
  }) async {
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
    // Streaming: bandwidth-probe the latency leaders (<=4).
    if (group.streaming && !_playing) {
      final leaders = candidates.where((e) => fresh[e.tag] != null).toList()
        ..sort((a, b) => fresh[a.tag]!.compareTo(fresh[b.tag]!));
      for (final leader in leaders.take(4)) {
        await _probeBandwidth(planGroup, leader);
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
  static Future<void> refreshAll({bool afterManualTest = false}) async {
    if (_running) return;
    if (!await VPNService.getStarted()) return;
    final plan = VPNService.lastServicePlan;
    if (plan == null) return;
    _running = true;
    try {
      for (final planGroup in plan.groups) {
        await refreshGroup(planGroup, afterManualTest: afterManualTest);
      }
    } catch (e, stack) {
      Log.w('service-group refresh failed: $e $stack');
    } finally {
      _running = false;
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
      if (ms == null || ms > kDegradedLatencyMs) {
        await refreshGroup(planGroup);
      }
    }
  }

  /// Status snapshot for the home card / service page. Current exit
  /// label always names the kind (Proton vs 家宽 vs WARP...).
  static Future<List<GroupStatus>> statuses() async {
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
        if (group.streaming && score?.bandwidthMbps == null) '未测带宽',
      ];
      result.add(
        GroupStatus(
          group: group,
          currentTag: currentTag,
          currentLabel: current?.label ?? currentTag,
          currentKind: current?.kind,
          latencyMs: score?.latencyMs,
          bandwidthMbps: score?.bandwidthMbps,
          note: notes.join(' · '),
          ok: score?.alive ?? false,
          warn: notes.isNotEmpty,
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

  static Future<void> _maybeReplaceDeadHomeSlots(List<ExitScore> scores) async {
    final setting = SettingManager.getConfig();
    final pool = setting.exitPool;
    if (!pool.homeEnabled || pool.homeSlots.isEmpty) return;
    var changed = false;
    for (final slot in pool.homeSlots) {
      final score = scores.where((s) => s.tag == slot.tag);
      if (score.isEmpty) continue;
      if (score.first.alive) {
        slot.failures = 0;
        slot.latencyMs = score.first.latencyMs;
      } else {
        slot.failures++;
        changed = true;
      }
    }
    if (!changed) return;
    await SettingManager.save();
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
      return null;
    } catch (e) {
      return e.toString();
    }
  }
}
