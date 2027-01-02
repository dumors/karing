// Orchestrates automatic latency refresh + node switching.
//
// Policy lives in auto_latency.dart (pure, unit-tested); this class
// wires it to the running core:
// * app resume/reopen with stale (>10min or never measured) latency
//   data -> probe a candidate subset across ALL enabled
//   subscriptions (current + each subscription's historically
//   fastest 12 + 4 unmeasured samples; ~26 probes for two
//   subscriptions instead of 600+, concurrency = the existing
//   latency-check setting, 6 on mobile, generate_204 target);
// * every 3 minutes while connected -> probe current + candidates
//   and switch only if the current node died or clearly degraded
//   (>1000ms with a much faster candidate), 10min cooldown after
//   any automatic switch;
// * manual node picks are respected while usable; overriding a
//   dead/degraded manual pick switches AND notifies via the switch
//   handler's reason (home shows it), never silently;
// * auto (urltest) mode: the core group already re-probes every
//   3min and picks fastest within 50ms tolerance, so on resume we
//   force one group recheck (clash_api /group/urltest/delay) plus
//   refresh displayed latencies; we do not fight the core by
//   pinning a concrete node.
//
// Switching itself is delegated to a handler registered by the home
// screen (it owns setServerAndReload + the notice UI); TV/Windows
// reuse the same manager through the same home screen.
import 'dart:async';
import 'dart:math';

import 'package:karing/app/local_services/vpn_service.dart';
import 'package:karing/app/modules/server_manager.dart';
import 'package:karing/app/modules/service_group_engine.dart';
import 'package:karing/app/modules/setting_manager.dart';
import 'package:karing/app/utils/app_lifecycle_state_notify.dart';
import 'package:karing/app/utils/auto_latency.dart';
import 'package:karing/app/utils/clash_api.dart';
import 'package:karing/app/utils/log.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';

/// Performs the actual switch to [target] and shows [reason] to the
/// user when [notify] is true. Returns an error string or null.
typedef AutoSwitchHandler =
    Future<String?> Function(ProxyConfig target, String reason, bool notify);

class AutoLatencyManager {
  AutoLatencyManager._();

  static AutoSwitchHandler? _switchHandler;
  static Timer? _degradedTimer;
  static bool _running = false;
  static DateTime? _lastAutoSwitchAt;
  static bool _started = false;

  static void setSwitchHandler(AutoSwitchHandler? handler) {
    _switchHandler = handler;
  }

  /// Register resume hook + degraded-check timer. Idempotent.
  static void start() {
    if (_started) return;
    _started = true;
    AppLifecycleStateNofity.onStateResumed('auto-latency', () {
      // Let the UI settle / core state sync first.
      Future.delayed(const Duration(seconds: 2), () {
        maybeRefreshOnResume();
      });
    });
    _degradedTimer = Timer.periodic(kDegradedCheckInterval, (_) {
      checkDegraded();
    });
    // Full automation: connect/resume/periodic bandwidth measure +
    // fastest-pick for streaming groups, collapse recovery. The
    // user never has to tap a speed-test button.
    ServiceGroupEngine.startAutomation();
    // Manual speed test finished -> apply the result immediately
    // (switch to fastest measured) unless the user locked the
    // current node. Our own candidate probing does not go through
    // the scheduler, so this cannot loop.
    ServerManager.onEventTestLatency(0xA0701A7E, (groupid, tag, start, finish) {
      if (finish) {
        applyAfterManualTest();
      }
    });
  }

  static void stop() {
    ServiceGroupEngine.stopAutomation();
    _degradedTimer?.cancel();
    _degradedTimer = null;
    _started = false;
  }

  static bool get _locked =>
      SettingManager.getConfig().autoSelect.lockCurrentServer;

  static bool get _cooldownActive {
    final last = _lastAutoSwitchAt;
    if (last == null) return false;
    return DateTime.now().difference(last) < kAutoSwitchCooldown;
  }

  /// Newest latency measurement across enabled subscriptions.
  static DateTime? newestMeasurement() {
    int? newest;
    for (final item in ServerManager.getConfig().items) {
      if (!item.enable) continue;
      for (final server in item.servers) {
        final at = server.latencyUpdatedAtMs;
        if (at != null && (newest == null || at > newest)) newest = at;
      }
    }
    return newest == null ? null : DateTime.fromMillisecondsSinceEpoch(newest);
  }

  /// Resume/reopen entry: refresh only when data is stale.
  static Future<void> maybeRefreshOnResume() async {
    if (!await VPNService.getStarted()) return;
    final newest = newestMeasurement();
    if (!isLatencyStale(newest, DateTime.now())) {
      // Latency fresh, but streaming bandwidth may be unknown/stale:
      // the engine tick measures it automatically on resume.
      await ServiceGroupEngine.autoTick();
      return;
    }
    Log.d(
      'auto-latency: resume, latency data stale '
      '(newest=$newest), refreshing candidates',
    );
    await _refreshAndMaybeSwitch(resumeRefresh: true);
  }

  /// Periodic connected-state check: only a dead/degraded current
  /// node causes a switch; otherwise this just refreshes numbers.
  static Future<void> checkDegraded() async {
    if (AppLifecycleStateNofity.isPaused()) return;
    if (!await VPNService.getStarted()) return;
    // Service groups have their own current picks to keep healthy,
    // whatever the final outbound mode is.
    await ServiceGroupEngine.refreshCurrentPicks();
    final current = VPNService.getCurrent();
    if (_isAutoSelection(current)) return;
    if (_isDirectOrBlock(current)) return;
    await _refreshAndMaybeSwitch(resumeRefresh: false);
  }

  static bool _isAutoSelection(ProxyConfig current) =>
      current.groupid == ServerManager.getUrltestGroupId() ||
      current.type == kOutboundTypeUrltest;

  static bool _isDirectOrBlock(ProxyConfig current) =>
      current.groupid == ServerManager.getDirectGroupId() ||
      current.groupid == ServerManager.getBlockGroupId() ||
      current.tag == kOutboundTagDirect ||
      current.tag == kOutboundTagBlock ||
      current.tag.isEmpty;

  /// A user-triggered latency test just finished: apply its result
  /// now instead of requiring a manual tap on auto-select. Auto
  /// (urltest) mode is handled by the home screen's recheck; here
  /// we cover a concrete current node. Locked = numbers only.
  static Future<void> applyAfterManualTest() async {
    if (_locked) {
      Log.d('auto-latency: manual test done, node locked, no switch');
      return;
    }
    if (!await VPNService.getStarted()) return;
    final current = VPNService.getCurrent();
    if (_isAutoSelection(current)) {
      // Auto mode: measured results drive the selector directly
      // (previously only a full core urltest re-probe was triggered
      // and the list's fastest node never took effect).
      await ServiceGroupEngine.applyAfterManualTest();
      return;
    }
    if (_isDirectOrBlock(current)) {
      await ServiceGroupEngine.refreshAll(afterManualTest: true);
      return;
    }

    int? currentDelay;
    LatencyCandidate? best;
    ProxyConfig? bestServer;
    for (final item in ServerManager.getConfig().items) {
      if (!item.enable) continue;
      for (final server in item.servers) {
        final delay = int.tryParse(server.latency);
        if (server.groupid == current.groupid && server.tag == current.tag) {
          currentDelay = delay;
          continue;
        }
        if (delay == null || delay <= 0) continue;
        if (best == null || delay < best.delayMs!) {
          best = LatencyCandidate(
            groupid: item.groupid,
            tag: server.tag,
            delayMs: delay,
          );
          bestServer = server;
        }
      }
    }
    if (best == null || bestServer == null) return;
    final decision = decideSwitch(
      currentDelayMs: currentDelay,
      // Current node was not in the tested set / failed: unknown
      // counts as must-move when a measured fastest exists.
      currentFailed: currentDelay == null,
      best: best,
      manualSelection: true,
      cooldownActive: false,
      resumeRefresh: false,
      locked: _locked,
      afterManualTest: true,
    );
    Log.d(
      'auto-latency: after manual test decision '
      '${decision.action} ${decision.reason}',
    );
    if (!decision.shouldSwitch) return;
    final handler = _switchHandler;
    if (handler == null) return;
    final reason =
        '测速完成，已自动切换到最快节点 ${bestServer.tag}'
        '（${best.delayMs}ms）';
    final error = await handler(bestServer, reason, true);
    if (error == null) {
      _lastAutoSwitchAt = DateTime.now();
    } else {
      Log.w('auto-latency: after-test switch failed: $error');
    }
    await ServiceGroupEngine.refreshAll(afterManualTest: true);
  }

  static Future<void> _refreshAndMaybeSwitch({
    required bool resumeRefresh,
  }) async {
    if (_running) return;
    _running = true;
    try {
      final current = VPNService.getCurrent();
      final manual = !_isAutoSelection(current) && !_isDirectOrBlock(current);

      // Candidate pool across every enabled subscription.
      final groups = <List<LatencyCandidate>>[];
      final byKey = <String, ProxyConfig>{};
      for (final item in ServerManager.getConfig().items) {
        if (!item.enable || item.servers.isEmpty) continue;
        final group = <LatencyCandidate>[];
        for (final server in item.servers) {
          group.add(
            LatencyCandidate(
              groupid: item.groupid,
              tag: server.tag,
              delayMs: server.latencyHistoryMs,
            ),
          );
          byKey['${item.groupid}\u0000${server.tag}'] = server;
        }
        groups.add(group);
      }
      if (groups.isEmpty) return;

      LatencyCandidate? currentCandidate;
      if (manual) {
        final cur = byKey['${current.groupid}\u0000${current.tag}'];
        currentCandidate = LatencyCandidate(
          groupid: current.groupid,
          tag: current.tag,
          delayMs: cur?.latencyHistoryMs,
        );
      }
      final candidates = pickCandidates(
        groups: groups,
        current: currentCandidate,
        random: Random(),
      );
      Log.d(
        'auto-latency: probing ${candidates.length} candidates '
        'across ${groups.length} subscription(s), manual=$manual, '
        'resume=$resumeRefresh',
      );

      // Probe with bounded concurrency (existing setting: 6 mobile).
      final settings = SettingManager.getConfig();
      final concurrency = max(1, settings.latencyCheckConcurrency);
      final measured = <String, int?>{}; // tag -> delay or null(failed)
      var next = 0;
      Future<void> worker() async {
        while (next < candidates.length) {
          final candidate = candidates[next++];
          if (measured.containsKey(candidate.tag)) continue;
          final result = await ClashApi.getDelay(
            settings.proxy.controlPort,
            candidate.tag,
            settings.urlTestTimeout,
            targetUrl: settings.urlTest,
          );
          final delay = result.data == null ? null : int.tryParse(result.data!);
          measured[candidate.tag] = delay;
          // Reflect into every subscription copy of this tag so the
          // list display + history stay consistent.
          for (final item in ServerManager.getConfig().items) {
            if (!item.enable) continue;
            final server = item.getByTag(candidate.tag);
            if (server == null) continue;
            if (delay != null) {
              ServerManager.updateByDelay(delay.toString(), server);
            } else {
              ServerManager.updateByDelayResult({
                'err': result.error?.message ?? 'probe failed',
              }, server);
            }
          }
        }
      }

      await Future.wait([
        for (var i = 0; i < min(concurrency, candidates.length); i++) worker(),
      ]);
      await ServerManager.saveServerConfig();

      if (!manual) {
        // Auto mode: the app layer is the brain now. Apply the
        // freshly measured subset to the final selector (sticky /
        // clearly-better rules), then refresh service groups from
        // the same measurements. No 600-member core re-probe.
        final currentTag = VPNService.getCurrentRealTag();
        final currentDelay = measured[currentTag];
        LatencyCandidate? best;
        for (final candidate in candidates) {
          if (candidate.tag == currentTag) continue;
          final delay = measured[candidate.tag];
          if (delay == null) continue;
          if (best == null || delay < best.delayMs!) {
            best = candidate.withDelay(delay);
          }
        }
        final decision = decideSwitch(
          currentDelayMs: currentDelay,
          currentFailed:
              measured.containsKey(currentTag) && currentDelay == null,
          best: best,
          manualSelection: false,
          cooldownActive: _cooldownActive,
          resumeRefresh: resumeRefresh,
          locked: _locked,
        );
        Log.d('auto-latency: auto decision ${decision.reason}');
        if (decision.shouldSwitch && decision.target != null) {
          final error = await VPNService.switchToTag(
            decision.target!.tag,
            why: 'resume refresh: ${decision.reason}',
          );
          if (error == null) {
            _lastAutoSwitchAt = DateTime.now();
            ServerManager.getUse().selectDefault = decision.target!.tag;
            ServerManager.saveUse();
          }
        }
        await ServerManager.updateLatencyByHistory();
        await ServiceGroupEngine.refreshAll();
        return;
      }

      final currentDelay = measured[current.tag];
      LatencyCandidate? best;
      for (final candidate in candidates) {
        if (candidate.tag == current.tag) continue;
        final delay = measured[candidate.tag];
        if (delay == null) continue;
        if (best == null || delay < best.delayMs!) {
          best = candidate.withDelay(delay);
        }
      }
      final decision = decideSwitch(
        currentDelayMs: currentDelay,
        currentFailed:
            measured.containsKey(current.tag) && currentDelay == null,
        best: best,
        manualSelection: manual,
        cooldownActive: _cooldownActive,
        resumeRefresh: resumeRefresh,
        locked: _locked,
      );
      Log.d('auto-latency: decision ${decision.action} ${decision.reason}');
      if (!decision.shouldSwitch || decision.target == null) return;

      final target =
          byKey['${decision.target!.groupid}\u0000${decision.target!.tag}'];
      if (target == null) return;
      final handler = _switchHandler;
      if (handler == null) {
        Log.w('auto-latency: switch needed but no handler registered');
        return;
      }
      final reason =
          '当前节点 ${current.tag} '
          '${currentDelay == null ? "已失效" : "延迟 ${currentDelay}ms"}，'
          '已自动切换到 ${target.tag}（${decision.target!.delayMs}ms）';
      final error = await handler(target, reason, decision.notify);
      if (error == null) {
        _lastAutoSwitchAt = DateTime.now();
      } else {
        Log.w('auto-latency: switch failed: $error');
      }
    } catch (e, stack) {
      Log.w('auto-latency: refresh failed: $e $stack');
    } finally {
      _running = false;
    }
  }
}
