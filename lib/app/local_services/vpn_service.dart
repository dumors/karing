// VPN orchestration: settings + subscriptions + diversion rules ->
// official sing-box config file -> native vpn_service start/stop ->
// real-site validation.
//
// "Connected" means a real site (default YouTube, configurable via the
// urlTest setting) was actually opened through the effective outbound
// after the core started, probed via the official clash_api delay
// endpoint (see connection_validator.dart for why that route). Auto
// mode walks candidates and switches until one passes; a manually
// picked node is never switched behind the user's back. Total failure
// stops the core and returns a classified reason (DNS / timeout /
// exit blocked / core not running / node unreachable). Native state
// events reporting "connected" are suppressed while validation runs,
// so the UI can never show fake green.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:karing/app/local_services/connection_validator.dart';
import 'package:karing/app/modules/server_manager.dart';
import 'package:karing/app/modules/usque_manager.dart';
import 'package:karing/app/modules/setting_manager.dart';
import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/clash_api.dart';
import 'package:karing/app/utils/connections_stats.dart';
import 'package:karing/app/utils/log.dart';
import 'package:karing/app/utils/path_utils.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/service_groups.dart';
import 'package:karing/app/utils/rule_set_files.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';
import 'package:tuple/tuple.dart';
import 'package:vpn_service/proxy_manager.dart';
import 'package:vpn_service/vpn_service.dart';

class VPNServiceSetServerOptions {
  String Function({required Object p}) disabledServerError =
      ({required Object p}) => '[$p] server is disabled';
  String Function({required Object p}) invalidServerError =
      ({required Object p}) => '[$p] invalid server';
  String expiredServerError = 'server is expired';
  Set<String> allOutboundsTags = {};
  // Nodes skipped because the official core cannot run them, etc.
  // Surfaced to the caller instead of silently vanishing.
  List<String> warnings = [];
}

class VPNService {
  static final List<
    Future<void> Function(FlutterVpnServiceState, Map<String, String>)
  >
  onEventStateChanged = [];

  static FlutterVpnServiceState _state = FlutterVpnServiceState.disconnected;
  static ProxyConfig _current = ProxyConfig();
  static CurrentServerForUrltest _currentServerForUrltest =
      CurrentServerForUrltest();
  static String _configPath = '';
  static bool _tunMode = false;
  static StreamSubscription<FlutterVpnServiceState>? _stateSubscription;
  static bool? _runAsAdminCache;

  // --- Real-site validation state (set by setServer, used by
  // start/reload) ---
  static Set<String> _nodeTags = {};
  static String _effectiveFinalTag = '';

  /// User-visible notice (manual node died -> auto fallback...).
  /// Home screen registers the toast.
  static void Function(String message)? onNotice;
  static bool _validating = false;
  static int _generation = 0;

  // Local core runtime (official clash_api reports no start time).
  // Recorded when state first enters connected/connectedUnverified;
  // cleared on disconnected. If the core was already running when
  // the app (re)started, the record is an observation start only
  // (coreRuntimeIsObservationStart), not the core's real start.
  static final CoreRuntimeTracker _runtimeTracker = CoreRuntimeTracker();
  static bool _coreStartedByThisProcess = false;

  /// Elapsed core runtime, or null when no running core observed.
  static Duration? coreRuntime({DateTime? now}) =>
      _runtimeTracker.elapsed(now ?? DateTime.now());

  /// True when [coreRuntime] counts from first observation of an
  /// already-running core (app restart), not from core start.
  static bool get coreRuntimeIsObservationStart =>
      _runtimeTracker.isObservationStart;

  /// Outcome of the most recent post-connect validation, for UI /
  /// diagnostics. Null until the first start/reload validates.
  static ValidationOutcome? lastValidationOutcome;

  /// Selector-switch history for diagnostics: every candidate
  /// switch (validation / auto-apply / degraded) with its
  /// clash_api result, so a failure report shows what was tried
  /// instead of only core-restart logs.
  static final List<String> selectorSwitchLog = [];

  /// Tag the selector defaults to in the generated config (the
  /// effective final outbound before wrapping).
  static String _selectorDefaultTag = '';

  static String get selectorDefaultTag => _selectorDefaultTag;

  /// Last planned service groups + exit pool (UI status / engine).
  static ServicePlan? lastServicePlan;
  static List<ExitCandidate> lastExits = [];

  // Test hooks (unit tests mock ClashApi / native channel through
  // these instead of a live core). Production code leaves them null.
  static RealSiteProbe? validationProbeOverride;
  static Future<String?> Function(String finalTag)?
  validationCurrentPickOverride;
  static ValidationOptions? validationOptionsOverride;

  /// Test hook replacing the clash_api selector PUT.
  static Future<String?> Function(String tag)? selectorSwitchOverride;
  static String? ruleSetBaseDirOverride;

  /// Test hook: fake UsqueManager (fake process) instead of the
  /// real child-process host. Production leaves this null.
  static UsqueManager? usqueManagerOverride;
  static UsqueManager get usque =>
      usqueManagerOverride ?? UsqueManager.instance;

  /// Reset static state between unit tests.
  static void resetForTest() {
    _state = FlutterVpnServiceState.disconnected;
    _current = ProxyConfig();
    _currentServerForUrltest = CurrentServerForUrltest();
    _configPath = '';
    _tunMode = false;
    _nodeTags = {};
    _effectiveFinalTag = '';
    _validating = false;
    _generation++;
    _runtimeTracker.reset();
    _systemProxySetByUs = false;
    _coreStartedByThisProcess = false;
    lastValidationOutcome = null;
    selectorSwitchLog.clear();
    _selectorDefaultTag = '';
    validationProbeOverride = null;
    validationCurrentPickOverride = null;
    validationOptionsOverride = null;
    selectorSwitchOverride = null;
    ruleSetBaseDirOverride = null;
    usqueManagerOverride = null;
    lastServicePlan = null;
    lastExits = [];
    onEventStateChanged.clear();
  }

  static Future<void> preInit() async {
    // Nothing native to prepare yet; secret is generated in setServer.
  }

  static Future<void> init() async {
    _stateSubscription ??= FlutterVpnService.onStateChanged.listen(
      (state) => _setState(state),
      onError: (_) {
        // Native event channel absent (stage 2 skeleton): state stays
        // whatever getState() reports (invalid), never connected.
      },
    );
    await getState();
  }

  static Future<void> uninit() async {
    await stop();
    await _stateSubscription?.cancel();
    _stateSubscription = null;
  }

  static void _setState(FlutterVpnServiceState state) {
    // While real-site validation runs, a native "connected" report
    // only means the core process started — not that sites open.
    // Keep showing connecting until validation passes.
    if (_validating && state == FlutterVpnServiceState.connected) {
      state = FlutterVpnServiceState.connecting;
    }
    // Native only knows the core is up; it must not upgrade an
    // unverified connection back to plain connected.
    if (_state == FlutterVpnServiceState.connectedUnverified &&
        state == FlutterVpnServiceState.connected) {
      return;
    }
    if (_state == state) return;
    _state = state;
    _runtimeTracker.observe(
      running:
          state == FlutterVpnServiceState.connected ||
          state == FlutterVpnServiceState.connectedUnverified,
      disconnected: state == FlutterVpnServiceState.disconnected,
      startedByThisProcess: _coreStartedByThisProcess,
      now: DateTime.now(),
    );
    if (state == FlutterVpnServiceState.disconnected) {
      _coreStartedByThisProcess = false;
    }
    for (final callback in List.of(onEventStateChanged)) {
      callback(state, const {});
    }
  }

  static Future<FlutterVpnServiceState> getState() async {
    // While real-site validation runs, our connecting state is the
    // truth; a native "connected" only means the core process is up.
    if (_validating) return FlutterVpnServiceState.connecting;
    final state = await FlutterVpnService.getState();
    // Native lag: after validation passed we are connected even if
    // the native side still reports connecting. A native
    // disconnected/invalid report still wins (core died externally).
    if (_state == FlutterVpnServiceState.connected &&
        state == FlutterVpnServiceState.connecting) {
      return _state;
    }
    if (_state == FlutterVpnServiceState.connectedUnverified &&
        state == FlutterVpnServiceState.connected) {
      return _state;
    }
    // The skeleton native side reports invalid; only trust a real
    // connected/connecting report, and keep our own disconnected state
    // when we have never started.
    if (state != FlutterVpnServiceState.invalid ||
        _state == FlutterVpnServiceState.connected) {
      _setState(state);
    }
    return _state;
  }

  /// Core/TUN running (verified or not). Callers that need proof
  /// sites open must check state == connected specifically.
  static Future<bool> getStarted() async {
    final state = await getState();
    return state == FlutterVpnServiceState.connected ||
        state == FlutterVpnServiceState.connectedUnverified;
  }

  static Future<bool> getTunMode() async {
    if (Platform.isAndroid || Platform.isIOS) return true;
    return SettingManager.getConfig().tun.enable;
  }

  static void setCurrent(ProxyConfig current) {
    _current = current;
  }

  static ProxyConfig getCurrent() => _current;

  static void setCurrentServerForUrltest(CurrentServerForUrltest current) {
    _currentServerForUrltest = current;
  }

  /// The outbound tag traffic actually leaves through right now: the
  /// urltest winner when auto-selecting, else the selected node.
  static String getCurrentRealTag() {
    if (_current.groupid == ServerManager.getUrltestGroupId() ||
        _current.tag == kOutboundTagUrltest) {
      if (_currentServerForUrltest.now.isNotEmpty) {
        return _currentServerForUrltest.now;
      }
      return ServerManager.getUrltestTagForCustom(_current.tag);
    }
    if (_current.tag.isNotEmpty) return _current.tag;
    return kOutboundTagUrltest;
  }

  static bool currentIsDirect() {
    return _current.tag == kOutboundTagDirect ||
        _current.groupid == ServerManager.getDirectGroupId();
  }

  static bool isRunAsAdmin() {
    if (!Platform.isWindows) return false;
    if (_runAsAdminCache != null) return _runAsAdminCache!;
    try {
      // `net session` succeeds only from an elevated prompt.
      final result = Process.runSync('net', ['session']);
      _runAsAdminCache = result.exitCode == 0;
    } catch (_) {
      _runAsAdminCache = false;
    }
    return _runAsAdminCache!;
  }

  static List<String> getABIs() {
    switch (Abi.current()) {
      case Abi.androidArm64:
        return ['arm64-v8a'];
      case Abi.androidArm:
        return ['armeabi-v7a'];
      case Abi.androidX64:
        return ['x86_64'];
      case Abi.androidIA32:
        return ['x86'];
      default:
        return [];
    }
  }

  static Duration getTimeoutByOutboundCount(int count, bool tunMode) {
    // Core startup loads every outbound; give large subscriptions room
    // without hanging forever.
    final seconds = 15 + (count ~/ 500) * 5 + (tunMode ? 10 : 0);
    return Duration(seconds: seconds > 120 ? 120 : seconds);
  }

  static Future<List<int?>> getPortsByPrefer(bool preferProxy) async {
    final proxy = SettingManager.getConfig().proxy;
    final started = await getStarted();
    if (!started) return [null];
    return preferProxy
        ? [proxy.mixedForwardPort, null]
        : [null, proxy.mixedForwardPort];
  }

  static Future<List<int?>> getPortsBySetting(ProxyStrategy strategy) async {
    final proxy = SettingManager.getConfig().proxy;
    final started = await getStarted();
    switch (strategy) {
      case ProxyStrategy.onlyProxy:
        return started ? [proxy.mixedForwardPort] : [null];
      case ProxyStrategy.onlyDirect:
        return [null];
      case ProxyStrategy.preferProxy:
        return started ? [proxy.mixedForwardPort, null] : [null];
      case ProxyStrategy.preferDirect:
        return started ? [null, proxy.mixedForwardPort] : [null];
    }
  }

  static bool _systemProxySetByUs = false;

  static Future<bool> getSystemProxyEnable() => ProxyManager.isEnabled();

  /// Desktop system-proxy mode: when autoSetSystemProxy is on and
  /// TUN is off, connecting points the OS proxy at the mixed inbound
  /// and disconnecting removes it again (only if we set it). This
  /// wiring was missing in the skeleton: the setting existed but
  /// nothing applied it, so Windows traffic would never enter the
  /// core. Failures are logged, not hidden: validation already
  /// proved the core path; a proxy failure is surfaced in the log
  /// and the home system-proxy switch reads the real registry state.
  static Future<void> _applyAutoSystemProxy(bool enable) async {
    if (!Platform.isWindows && !Platform.isLinux) return;
    final setting = SettingManager.getConfig();
    if (enable) {
      if (!setting.proxy.autoSetSystemProxy) return;
      if (await getTunMode()) return;
      final error = await setSystemProxy(true);
      if (error == null) {
        _systemProxySetByUs = true;
      } else {
        Log.w('auto system proxy enable failed: ${error.message}');
      }
    } else if (_systemProxySetByUs) {
      _systemProxySetByUs = false;
      final error = await setSystemProxy(false);
      if (error != null) {
        Log.w('auto system proxy disable failed: ${error.message}');
      }
    }
  }

  static Future<ReturnResultError?> setSystemProxy(bool enable) async {
    final setting = SettingManager.getConfig();
    final error = await ProxyManager.setSystemProxy(
      enable,
      host: '127.0.0.1',
      port: setting.proxy.mixedRulePort,
      bypassDomains: setting.proxy.systemProxyBypassDomain,
    );
    return error == null ? null : ReturnResultError(error);
  }

  static Future<bool> getLaunchAtStartup() async {
    // Not implemented in the stage-2 skeleton; report the real answer
    // (not registered) rather than a remembered toggle.
    return false;
  }

  static Future<ReturnResultError?> setLaunchAtStartup(bool value) async {
    return ReturnResultError(
      'launch-at-startup registration is not implemented yet in the '
      'official-core build; the setting was NOT changed.',
    );
  }

  /// Prepare runtime files: core config directory plus the local
  /// built-in rule-set (.srs) files the current diversion rules need,
  /// copied from bundled assets into the runtime rule-set directory
  /// (the core cannot read Flutter assets / APK contents). Called
  /// after clean-cache deletes the profile data dir; setServer also
  /// ensures the files for its own diversion groups.
  static Future<void> prepareFiles() async {
    if (_configPath.isNotEmpty) {
      final dir = File(_configPath).parent;
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
    }
    try {
      final baseDir = ruleSetBaseDirOverride ?? await PathUtils.ruleSetDir();
      final diversion = ServerManager.getDiversionGroups();
      final needed = <String>{};
      if (diversion.error == null) {
        for (final group in diversion.data!) {
          needed.addAll(group.item1.ruleSetBuildIn);
          needed.addAll(group.item1.ruleSet.where(RuleSetFiles.isBuiltInEntry));
        }
      }
      final result = await RuleSetFiles.ensure(
        needed: needed,
        baseDir: baseDir,
      );
      for (final warning in result.warnings) {
        Log.w('prepareFiles: $warning');
      }
    } catch (e) {
      Log.w('prepareFiles rule-set preparation failed: $e');
    }
  }

  static Future<ReturnResultError?> uninstall() async {
    await stop();
    return ReturnResultError(
      'removing the system VPN configuration is not implemented yet in '
      'the official-core build.',
    );
  }

  static ReturnResultError convertErr(dynamic error) {
    if (error is ReturnResultError) return error;
    if (error is FlutterVpnServiceError) {
      return ReturnResultError(error.message);
    }
    return ReturnResultError(error.toString());
  }

  /// All node outbounds (no urltest groups), for node pickers.
  /// Fills [allOutboundsTags] and, when given, [allOutbounds]
  /// (item1 = ProxyConfigs, item2 = outbound JSON maps).
  static void getOutboundsWithoutUrltest(
    Set<String> allOutboundsTags,
    Tuple2<List<ProxyConfig>, List<dynamic>>? allOutbounds,
    dynamic a,
    dynamic b,
    dynamic c,
  ) {
    for (final item in ServerManager.getConfig().items) {
      if (!item.enable) continue;
      for (final server in item.servers) {
        if (server.tag.isEmpty) continue;
        allOutboundsTags.add(server.tag);
        if (allOutbounds != null) {
          allOutbounds.item1.add(server);
          try {
            final outbound = SingboxConfigBuilder.buildOutbound(server);
            if (outbound != null) allOutbounds.item2.add(outbound);
          } on UnsupportedError {
            // Picker still lists the node; setServer reports it loudly
            // if it is actually selected.
          }
        }
      }
    }
  }

  /// Custom urltest groups with members resolved against [allTags].
  static List<Tuple2<SingboxOutboundUrltest, List<String>>> getUrltests(
    Set<String> allTags, {
    bool uniTag = true,
    bool includeEmpty = false,
  }) {
    final result = <Tuple2<SingboxOutboundUrltest, List<String>>>[];
    final custom = ServerManager.getOrCreateCustomGroup();
    for (final urltest in custom.urltests) {
      final members = _resolveUrltestMembers(urltest, allTags);
      if (members.isEmpty && !includeEmpty) continue;
      final outbound = SingboxOutboundUrltest(
        tag: uniTag ? '$kOutboundTagUrltest-${urltest.remark}' : urltest.remark,
        outbounds: members,
        url: SingboxConfigBuilder.settings.urlTestUrl,
      );
      result.add(Tuple2(outbound, members));
    }
    return result;
  }

  static List<String> _resolveUrltestMembers(
    ProxyUrltest urltest,
    Set<String> allTags,
  ) {
    final members = <String>[];
    for (final tag in urltest.tags) {
      if (allTags.contains(tag) && !members.contains(tag)) {
        members.add(tag);
      }
    }
    for (final pattern in urltest.regexs) {
      RegExp? regex;
      try {
        regex = RegExp(pattern);
      } catch (_) {
        continue;
      }
      for (final tag in allTags) {
        if (regex.hasMatch(tag) && !members.contains(tag)) {
          members.add(tag);
        }
      }
    }
    return members;
  }

  static String _generateSecret() {
    final random = Random.secure();
    return List.generate(
      32,
      (_) => random.nextInt(16).toRadixString(16),
    ).join();
  }

  static void _applySettings(
    SingboxExportType type,
    String? host,
    String secret,
    String finalTag,
    Map<String, List<String>> customUrltests,
  ) {
    final setting = SettingManager.getConfig();
    final region = setting.regionCode.toLowerCase();
    final s = SingboxConfigBuilder.settings;
    s.host = host != null ? '0.0.0.0' : setting.proxy.host;
    s.mixedRulePort = setting.proxy.mixedRulePort;
    s.mixedDirectPort = setting.proxy.mixedDirectPort;
    s.mixedForwardPort = setting.proxy.mixedForwardPort;
    s.controlPort = setting.proxy.controlPort;
    s.clashSecret = secret;
    // At least info: validation failures surface the core log tail,
    // and dial/DNS errors are not emitted at error level reliably.
    s.logLevel =
        setting.dev.logLevel == 'error' ||
            setting.dev.logLevel == 'fatal' ||
            setting.dev.logLevel == 'panic'
        ? 'info'
        : setting.dev.logLevel;
    s.tunAddress = setting.tun.getAddress(setting.ipStrategy);
    s.tunMtu = setting.tun.mtu;
    s.tunStack = setting.tun.stack;
    s.tunAutoRoute = setting.tun.autoRoute;
    s.tunStrictRoute = setting.tun.strictRoute;
    s.ipStrategy = setting.ipStrategy.name;
    s.regionCode = region;
    s.resolverDns = setting.dns.getResolverDns(region, _tunMode);
    s.directDns = setting.dns.getDirectDns(region, _tunMode);
    s.proxyDns = setting.dns.getProxyDns(region, _tunMode);
    s.dnsProxyResolveMode = setting.dns.proxyResolveMode.name;
    // List/urltest latency target: lightweight by default
    // (generate_204 class). Real-site proof is the connection
    // validator's mixed-inbound fetch, not 300+ YouTube HEADs.
    s.urlTestUrl = setting.urlTest.isEmpty
        ? 'https://www.gstatic.com/generate_204'
        : setting.urlTest;
    // autoSelect settings really reach the core group now (they
    // never did): interval clamped to a probe round that can
    // finish, tolerance from the setting (0 = default 50ms).
    final intervalSec = setting.autoSelect.interval.inSeconds;
    final clampedInterval = intervalSec < 60
        ? 60
        : (intervalSec > 600 ? 600 : intervalSec);
    s.urlTestInterval = '${clampedInterval}s';
    s.urlTestTolerance = setting.autoSelect.tolerance.inMilliseconds > 0
        ? setting.autoSelect.tolerance.inMilliseconds
        : 50;
    s.urlTestIdleTimeout = '';
    s.proxyAll = setting.proxyAll;
    s.privateDirect = setting.privateDirect;
    s.finalOutboundTag = finalTag;
    s.customUrltests = customUrltests;
    s.ntpEnable = setting.ntp.enable;
    s.ntpServer = setting.ntp.server;
    s.ntpPort = setting.ntp.port;
  }

  /// Build the core config for [current] and write it to [savePath].
  /// Returns null on success, or the error to show the user.
  static Future<ReturnResultError?> setServer(
    ProxyConfig current,
    VPNServiceSetServerOptions options,
    SingboxExportType type,
    String? host,
    String secret,
    String savePath,
  ) async {
    _current = current;
    _tunMode = await getTunMode();
    if (current.groupid.isEmpty && current.tag.isEmpty) {
      return ReturnResultError(options.invalidServerError(p: current.tag));
    }
    final disable = ServerManager.getUse().disable;
    if (disable.contains(ServerUse.getDisableKey(current))) {
      return ReturnResultError(options.disabledServerError(p: current.tag));
    }

    // Collect node outbounds from enabled groups.
    final allOutbounds = <dynamic>[];
    final nodeTags = <String>{};
    for (final item in ServerManager.getConfig().items) {
      if (!item.enable) continue;
      for (final server in item.servers) {
        try {
          final outbound = SingboxConfigBuilder.buildOutbound(server);
          if (outbound == null) {
            options.warnings.add('节点 "${server.tag}" 信息不完整，已跳过');
            continue;
          }
          allOutbounds.add(outbound);
          nodeTags.add(server.tag);
        } on UnsupportedError catch (e) {
          if (server.tag == current.tag && server.groupid == current.groupid) {
            return ReturnResultError(e.message ?? e.toString());
          }
          options.warnings.add(e.message ?? e.toString());
        }
      }
    }
    // Exit pool: subscription nodes + WARP/home/Proton endpoints.
    final setting = SettingManager.getConfig();
    final exits = <ExitCandidate>[];
    for (final item in ServerManager.getConfig().items) {
      if (!item.enable) continue;
      for (final server in item.servers) {
        if (!nodeTags.contains(server.tag)) continue;
        exits.add(
          ExitCandidate(
            tag: server.tag,
            kind: ExitKind.subscription,
            label: server.tag,
            region: server.outletregion.isNotEmpty
                ? server.outletregion.toUpperCase()
                : detectRegionFromName(server.tag),
            regionVerified: server.outletregion.isNotEmpty,
            latencyMs: int.tryParse(server.latency) ?? server.latencyHistoryMs,
          ),
        );
      }
    }
    // MASQUE (usque): start the child process BEFORE planning so
    // the warp-masque socks outbound points at a live port. Failure
    // is a warning + honest absence, never a dead exit squatting
    // in the groups and never a blocked connection.
    int? masquePort;
    if (setting.exitPool.masqueEnabled) {
      final result = await usque.ensureRunning(
        team: setting.exitPool.masqueUseTeam,
      );
      masquePort = result.port;
      if (result.error != null) {
        options.warnings.add('${result.error}，本次已退回其他出口');
      }
    } else if (usque.running) {
      await usque.stop();
    }
    final specialTags = <String>{};
    for (final exit in setting.exitPool.enabledExits(masquePort: masquePort)) {
      allOutbounds.add(exit.endpoint);
      specialTags.add(exit.candidate.tag);
      exits.add(exit.candidate);
    }
    options.allOutboundsTags = {...nodeTags, ...specialTags};
    ServicePlan? servicePlan;
    try {
      servicePlan = planServiceGroups(setting.serviceGroups, exits);
      options.warnings.addAll(servicePlan.warnings);
      for (final entry in servicePlan.skipped.entries) {
        options.warnings.add('服务组 ${entry.key}: ${entry.value}');
      }
    } catch (e) {
      // Planning must never stop the core from starting: fall back
      // to the plain final outbound and say so.
      options.warnings.add('服务组规划失败，已回退普通自动选择: $e');
      servicePlan = null;
    }
    lastServicePlan = servicePlan;
    lastExits = exits;

    // Custom urltest groups.
    final customUrltests = <String, List<String>>{};
    final custom = ServerManager.getOrCreateCustomGroup();
    for (final urltest in custom.urltests) {
      final members = _resolveUrltestMembers(urltest, nodeTags);
      if (members.isNotEmpty) {
        customUrltests[urltest.remark] = members;
      }
    }

    // Final outbound: exactly what the user selected. Direct only when
    // the user selected direct — never as a silent fallback.
    final String finalTag;
    if (current.groupid == ServerManager.getUrltestGroupId() ||
        current.type == kOutboundTypeUrltest) {
      finalTag = ServerManager.getUrltestTagForCustom(current.tag);
    } else if (current.groupid == ServerManager.getDirectGroupId() ||
        current.tag == kOutboundTagDirect) {
      finalTag = kOutboundTagDirect;
    } else if (current.groupid == ServerManager.getBlockGroupId() ||
        current.tag == kOutboundTagBlock) {
      finalTag = kOutboundTagBlock;
    } else if (nodeTags.contains(current.tag)) {
      finalTag = current.tag;
    } else {
      return ReturnResultError(
        '${options.invalidServerError(p: current.tag)}: "${current.tag}" 不在已启用订阅的节点中',
      );
    }
    if (finalTag.startsWith('$kOutboundTagUrltest-') &&
        !customUrltests.containsKey(
          finalTag.substring(kOutboundTagUrltest.length + 1),
        )) {
      return ReturnResultError(
        '${options.invalidServerError(p: current.tag)}: urltest 组 "${current.tag}" 没有可用节点',
      );
    }

    final effectiveSecret = secret.isNotEmpty
        ? secret
        : (ClashApi.secret.isNotEmpty ? ClashApi.secret : _generateSecret());
    ClashApi.secret = effectiveSecret;
    _applySettings(type, host, effectiveSecret, finalTag, customUrltests);
    SingboxConfigBuilder.settings.servicePlan = servicePlan;
    SingboxConfigBuilder.settings.urltestMembers = pickUrltestMembers(
      exits,
      currentTag: current.tag,
    );

    final config = SingboxConfig();
    config.log = {
      'level': SingboxConfigBuilder.settings.logLevel,
      'timestamp': true,
    };
    config.ntp = SingboxConfigBuilder.ntp();
    final dns = SingboxConfigBuilder.dns(_tunMode, type, finalTag, null);
    if (dns.error != null) return dns.error;
    config.dns = dns.data;
    config.inbounds = SingboxConfigBuilder.inbounds(_tunMode, type);

    dynamic selectOutbound;
    try {
      selectOutbound = SingboxConfigBuilder.buildOutbound(current);
    } on UnsupportedError catch (e) {
      return ReturnResultError(e.message ?? e.toString());
    }
    final outbounds = SingboxConfigBuilder.outbounds(
      current.tag,
      {...nodeTags, ...specialTags},
      {},
      selectOutbound,
      allOutbounds,
      null,
      {},
      [],
      null,
      null,
      type,
    );
    if (outbounds.error != null) return outbounds.error;
    config.outbounds = outbounds.data!;
    config.endpoints = SingboxConfigBuilder.endpoints(config.outbounds);

    final diversion = ServerManager.getDiversionGroups();
    if (diversion.error != null) return diversion.error;

    // Local built-in rule-sets: copy the .srs files these diversion
    // rules reference from bundled assets to the runtime directory
    // and point route.rule_set there. Missing files are skipped with
    // warnings by the builder (existence predicate), never emitted
    // as paths the core would crash on.
    final neededRuleSets = <String>{};
    for (final group in diversion.data!) {
      neededRuleSets.addAll(group.item1.ruleSetBuildIn);
      neededRuleSets.addAll(
        group.item1.ruleSet.where(RuleSetFiles.isBuiltInEntry),
      );
    }
    final builderSettings = SingboxConfigBuilder.settings;
    builderSettings.extraRuleSets = ServerManager.getDiversionGroupConfig()
        .ruleSetItems
        .map((item) => item.toJson())
        .toList();
    builderSettings.ruleSetFileExists = (path) => File(path).existsSync();
    if (neededRuleSets.isNotEmpty) {
      final setting = SettingManager.getConfig();
      if (setting.ruleSets.useRemoteGeoSite ||
          setting.ruleSets.useRemoteGeoIp ||
          setting.ruleSets.useRemoteAcl) {
        options.warnings.add('远程 rule-set 更新暂未接线，本次使用内置本地 .srs 文件');
      }
      try {
        final baseDir = ruleSetBaseDirOverride ?? await PathUtils.ruleSetDir();
        final prepared = await RuleSetFiles.ensure(
          needed: neededRuleSets,
          baseDir: baseDir,
        );
        builderSettings.geositeDir = prepared.dirs['geosite'] ?? '';
        builderSettings.geoipDir = prepared.dirs['geoip'] ?? '';
        builderSettings.aclDir = prepared.dirs['acl'] ?? '';
        options.warnings.addAll(prepared.warnings);
      } catch (e) {
        builderSettings.geositeDir = '';
        builderSettings.geoipDir = '';
        builderSettings.aclDir = '';
        options.warnings.add('本地 rule-set 目录准备失败，相关分流条件已跳过: $e');
      }
    } else {
      builderSettings.geositeDir = '';
      builderSettings.geoipDir = '';
      builderSettings.aclDir = '';
    }

    config.route = SingboxConfigBuilder.route(
      builderSettings.geositeDir,
      builderSettings.geoipDir,
      builderSettings.aclDir,
      '',
      null,
      null,
      null,
      _tunMode,
      allOutbounds,
      {},
      null,
      diversion.data!,
      config.inbounds,
      config.dns,
      null,
      null,
      null,
      current.groupid,
      type,
    );
    options.warnings.addAll(config.route!.warnings);

    // MASQUE loop guard (Windows TUN): usque's own QUIC to
    // Cloudflare must go direct, never into the tunnel it feeds.
    // Android needs no rule (app UID is disallowed from the TUN).
    if (masquePort != null) {
      config.route!.rules.insert(0, {
        'process_name': ['usque.exe', 'libusque.so', 'usque'],
        'outbound': kOutboundTagDirect,
      });
    }

    // Wrap route.final in a selector outbound so candidate
    // switching (validation walk, auto-apply after a speed test,
    // degraded-node switch) is a clash_api PUT, never a config
    // regeneration + core restart per candidate (that restart loop
    // wiped measured latencies and still failed validation).
    // Direct/block finals stay unwrapped: no candidate to switch.
    final routeFinal = config.route!.finalOutbound;
    _selectorDefaultTag = routeFinal;
    if (routeFinal != kOutboundTagDirect &&
        routeFinal != kOutboundTagBlock &&
        routeFinal != kOutboundTagSelector) {
      final memberTags =
          <String>{
              for (final o in config.outbounds)
                if (o is Map && o['tag'] != null) o['tag'].toString(),
              for (final o in config.endpoints)
                if (o is Map && o['tag'] != null) o['tag'].toString(),
            }
            ..remove(kOutboundTagSelector)
            // Service selectors are route-rule targets, not final picks.
            ..removeWhere((tag) => tag.startsWith('svc-'));
      if (memberTags.contains(routeFinal)) {
        config.outbounds.insert(0, {
          'type': 'selector',
          'tag': kOutboundTagSelector,
          'outbounds': memberTags.toList(),
          'default': routeFinal,
        });
        config.route!.finalOutbound = kOutboundTagSelector;
      }
    }
    config.experimental = SingboxConfigBuilder.experimental();

    try {
      final file = File(savePath);
      await file.parent.create(recursive: true);
      const encoder = JsonEncoder.withIndent('  ');
      await file.writeAsString(encoder.convert(config), flush: true);
    } catch (e) {
      return ReturnResultError('write core config failed: $e');
    }
    _configPath = savePath;
    // Remember what start/reload must validate: the effective final
    // outbound (a "final" diversion group can override the selection)
    // and the candidate node tags present in this config.
    _nodeTags = {...nodeTags, ...specialTags};
    // Effective final BEFORE selector wrapping (validation logic
    // reasons about urltest/manual/direct, not the selector).
    _effectiveFinalTag = _selectorDefaultTag;
    return null;
  }

  /// Traffic-path probe: real HTTPS GET of [targetUrl] through the
  /// mixed (rule) inbound — the same path user traffic takes
  /// (fakeip DNS, route rules, current outbound), with Dart/OS TLS.
  /// This is the ground truth; clash_api delay false-negatived on
  /// every node on device while browsing worked.
  static Future<ProbeResult> _mixedTrafficProbe(
    String targetUrl,
    Duration timeout,
  ) async {
    final port = SettingManager.getConfig().proxy.mixedRulePort;
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = (uri) => 'PROXY 127.0.0.1:$port';
    final started = DateTime.now();
    try {
      final req = await client.getUrl(Uri.parse(targetUrl)).timeout(timeout);
      req.headers.set(HttpHeaders.userAgentHeader, 'EasyLink/0.0.1');
      final resp = await req.close().timeout(timeout);
      // Drain a bounded prefix so a stalled body cannot hang us.
      var read = 0;
      await for (final chunk in resp.timeout(timeout)) {
        read += chunk.length;
        if (read > 65536) break;
      }
      final ms = DateTime.now().difference(started).inMilliseconds;
      if (resp.statusCode < 500) {
        return ProbeResult.success('实际流量', targetUrl, ms);
      }
      return ProbeResult.failure(
        '实际流量',
        targetUrl,
        'mixed inbound GET $targetUrl -> HTTP ${resp.statusCode}',
      );
    } catch (e) {
      return ProbeResult.failure(
        '实际流量',
        targetUrl,
        'mixed inbound GET $targetUrl failed: $e',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Default probe: official clash_api delay against a real site.
  /// Per-outbound, so diversion rules cannot fake a pass.
  static Future<ProbeResult> _clashApiProbe(
    String tag,
    String targetUrl,
    Duration timeout,
  ) async {
    final controlPort = SettingManager.getConfig().proxy.controlPort;
    final timeoutSec = timeout.inSeconds < 1 ? 1 : timeout.inSeconds;
    final result = await ClashApi.getDelay(
      controlPort,
      tag,
      timeoutSec,
      targetUrl: targetUrl,
    );
    if (result.error != null) {
      return ProbeResult.failure(tag, targetUrl, result.error!.message);
    }
    return ProbeResult.success(
      tag,
      targetUrl,
      int.tryParse(result.data ?? '') ?? 0,
    );
  }

  static List<CandidateNode> _candidateNodes(Set<String> tags) {
    final latencyByTag = <String, int?>{};
    for (final item in ServerManager.getConfig().items) {
      if (!item.enable) continue;
      for (final server in item.servers) {
        if (!tags.contains(server.tag)) continue;
        latencyByTag[server.tag] = int.tryParse(server.latency);
      }
    }
    return tags
        .map((tag) => CandidateNode(tag, latencyMs: latencyByTag[tag]))
        .toList();
  }

  /// Build the validation request for the effective final outbound.
  static Future<ValidationRequest> _validationRequest() async {
    final settingUrlTest = SettingManager.getConfig().urlTest;
    final target =
        settingUrlTest.isEmpty || settingUrlTest.contains('generate_204')
        ? kRealSiteUrlTestUrl
        : settingUrlTest;
    final classifyTarget = target.contains('youtube.com')
        ? 'https://www.google.com/'
        : kRealSiteUrlTestUrl;
    final options = validationOptionsOverride ?? const ValidationOptions();
    final finalTag = _effectiveFinalTag;

    ValidationRequest request(
      ValidationMode mode,
      List<String> candidates, {
      String? currentPick,
    }) => ValidationRequest(
      mode: mode,
      candidates: candidates,
      targetUrl: target,
      currentPick: currentPick,
      classifyTargetUrl: classifyTarget,
      options: options,
    );

    if (finalTag == kOutboundTagBlock) {
      return request(ValidationMode.block, const []);
    }
    if (finalTag == kOutboundTagDirect) {
      return request(ValidationMode.direct, const [kOutboundTagDirect]);
    }
    final isUrltest =
        finalTag == kOutboundTagUrltest ||
        finalTag.startsWith('$kOutboundTagUrltest-');
    if (!isUrltest) {
      // Manually picked node: try it first; if dead, walk the auto
      // candidates and switch with a notice — never stay pinned to
      // a dead manual node (real-device timeout, traffic stuck).
      final fallbacks = orderCandidates(
        _candidateNodes(_nodeTags.difference({finalTag})),
      );
      return request(ValidationMode.manual, [finalTag, ...fallbacks]);
    }

    // Auto: candidates are the urltest group's members (custom group
    // members when a custom group is effective, else all nodes in
    // the config), fastest known first, current pick first.
    var memberTags = _nodeTags;
    if (finalTag.startsWith('$kOutboundTagUrltest-')) {
      final remark = finalTag.substring(kOutboundTagUrltest.length + 1);
      for (final urltest in ServerManager.getOrCreateCustomGroup().urltests) {
        if (urltest.remark == remark) {
          memberTags = _resolveUrltestMembers(urltest, _nodeTags).toSet();
          break;
        }
      }
    }
    String? currentPick;
    if (validationCurrentPickOverride != null) {
      currentPick = await validationCurrentPickOverride!(finalTag);
    } else if (validationProbeOverride == null) {
      final controlPort = SettingManager.getConfig().proxy.controlPort;
      final current = await ClashApi.getCurrentServerForUrltest(
        finalTag,
        controlPort,
      );
      if (current.error == null && current.data!.now.isNotEmpty) {
        currentPick = current.data!.now;
      }
    }
    return request(
      ValidationMode.auto,
      orderCandidates(_candidateNodes(memberTags), currentPick: currentPick),
      currentPick: currentPick,
    );
  }

  /// Switch traffic to candidate [tag] through the selector
  /// outbound via clash_api. No config regeneration, no core
  /// restart: measured latencies and live connections survive.
  /// Returns null on success or an error detail; every attempt is
  /// recorded in [selectorSwitchLog] for diagnostics.
  static Future<String?> switchToTag(String tag, {String why = ''}) =>
      switchSelector(kOutboundTagSelector, tag, why: why);

  /// Switch any selector (final or svc-<id>) via clash_api PUT.
  static Future<String?> switchSelector(
    String selectorTag,
    String tag, {
    String why = '',
  }) async {
    final controlPort = SettingManager.getConfig().proxy.controlPort;
    final error = selectorSwitchOverride != null
        ? await selectorSwitchOverride!(tag)
        : await ClashApi.selectProxy(controlPort, selectorTag, tag);
    final entry =
        '${DateTime.now().toIso8601String()} selector '
        '$selectorTag -> $tag'
        '${why.isEmpty ? '' : ' ($why)'}: '
        '${error == null ? 'ok' : 'FAILED $error'}';
    selectorSwitchLog.add(entry);
    if (selectorSwitchLog.length > 50) {
      selectorSwitchLog.removeRange(0, selectorSwitchLog.length - 50);
    }
    Log.i(entry);
    if (error == null && selectorTag == kOutboundTagSelector) {
      _currentServerForUrltest.now = tag;
    }
    return error;
  }

  static Future<String?> _pinCandidate(String tag) =>
      switchToTag(tag, why: 'validation candidate');

  /// Core log tail (dial/DNS reasons) formatted for the failure
  /// message. Empty when the native side has no log.
  static Future<String> _coreLogTailForFailure() async {
    try {
      final tail = await FlutterVpnService.getCoreLogTail(maxLines: 30);
      final lines = tail
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      if (lines.isEmpty) return '';
      final shown = lines.length > 12
          ? lines.sublist(lines.length - 12)
          : lines;
      return '\n核心日志（最近 ${shown.length} 行）：\n${shown.join('\n')}';
    } catch (_) {
      return '';
    }
  }

  /// Run real-site validation after the core reports started. Only a
  /// pass may set state connected; failure stops the core and returns
  /// the classified reason.
  static Future<ReturnResultError?> _validateAndFinish(int generation) async {
    _validating = true;
    _setState(FlutterVpnServiceState.connecting);
    try {
      final request = await _validationRequest();
      final validator = ConnectionValidator(
        probe: validationProbeOverride ?? _clashApiProbe,
        trafficProbe: validationProbeOverride != null
            ? null
            : _mixedTrafficProbe,
        pin: _pinCandidate,
        onAttempt: (attempt) => Log.i('real-site validation: $attempt'),
      );
      final outcome = await validator.validate(
        request,
        isCancelled: () => generation != _generation,
      );
      lastValidationOutcome = outcome;
      Log.i('real-site validation outcome: ${outcome.message}');
      if (outcome.cancelled || generation != _generation) {
        return ReturnResultError(outcome.message);
      }
      if (outcome.ok) {
        if (outcome.validatedTag != null &&
            (request.mode == ValidationMode.auto || outcome.fellBack)) {
          _currentServerForUrltest.now = outcome.validatedTag!;
        }
        if (outcome.fellBack && outcome.validatedTag != null) {
          // Dead manual pick: selection becomes auto (the validated
          // fallback serves now) and the user is told, not surprised.
          ServerManager.getUse().selectDefault = outcome.validatedTag!;
          ServerManager.saveUse();
          onNotice?.call(outcome.message);
        }
        _validating = false;
        _setState(FlutterVpnServiceState.connected);
        await _applyAutoSystemProxy(true);
        return null;
      }
      _validating = false;
      // All candidates failed: hand the selector back to its
      // default (urltest group in auto mode) instead of leaving
      // traffic pinned to the last failed candidate.
      if (_selectorDefaultTag.isNotEmpty &&
          _selectorDefaultTag != kOutboundTagDirect &&
          _selectorDefaultTag != kOutboundTagBlock) {
        await switchToTag(
          _selectorDefaultTag,
          why: 'validation failed, restore default',
        );
      }
      final logTail = await _coreLogTailForFailure();
      if (outcome.category == ConnectionFailureCategory.coreNotRunning) {
        await FlutterVpnService.stop();
        _setState(FlutterVpnServiceState.disconnected);
        await _applyAutoSystemProxy(false);
        return ReturnResultError('[核心未启动]$logTail\n详情：${outcome.message}');
      }
      // Probe failure is not proof traffic cannot flow (the probe
      // target may be exit-blocked, or the probe path itself may be
      // broken), and stopping the core leaves the user with nothing
      // to try. Keep the core running but NEVER as plain connected:
      // distinct unverified state, reason + core log shown, user can
      // try real browsing or tap disconnect.
      _setState(FlutterVpnServiceState.connectedUnverified);
      await _applyAutoSystemProxy(true);
      // Core log FIRST, right after the headline: it carries the
      // real dial/DNS error, and the dialog is screenshotted for
      // diagnosis — burying it after the candidate list meant it
      // never made it into the screenshot.
      return ReturnResultError(
        '[未验证通过] 核心保持运行但未验证通过'
        '（状态显示为未验证，不是已连接）：可以试开网站，或点开关断开。'
        '$logTail\n详情：${outcome.message}',
      );
    } finally {
      _validating = false;
    }
  }

  static Future<ReturnResultError?> start(Duration timeout) async {
    if (_configPath.isEmpty) {
      return ReturnResultError(
        'core config has not been generated yet (setServer not called)',
      );
    }
    final generation = ++_generation;
    _validating = true;
    _setState(FlutterVpnServiceState.connecting);
    final error = await FlutterVpnService.start(
      configPath: _configPath,
      tunMode: _tunMode,
      timeout: timeout,
    );
    if (error != null) {
      _validating = false;
      _setState(FlutterVpnServiceState.disconnected);
      await usque.stop();
      return ReturnResultError(
        '[${ConnectionFailureCategory.coreNotRunning.label}] '
        '核心启动失败，未显示已连接: ${error.message}',
      );
    }
    _coreStartedByThisProcess = true;
    if (generation != _generation) {
      _validating = false;
      return ReturnResultError('[已取消] 连接被取消，未显示已连接');
    }
    return _validateAndFinish(generation);
  }

  static Future<ReturnResultError?> reload(Duration timeout) async {
    if (_configPath.isEmpty) {
      return ReturnResultError(
        'core config has not been generated yet (setServer not called)',
      );
    }
    final generation = ++_generation;
    _validating = true;
    // Reloading is not "connected" until the new config proves it can
    // open a real site.
    _setState(FlutterVpnServiceState.connecting);
    final error = await FlutterVpnService.reload(
      configPath: _configPath,
      tunMode: _tunMode,
      timeout: timeout,
    );
    if (error != null) {
      _validating = false;
      await FlutterVpnService.stop();
      await usque.stop();
      _setState(FlutterVpnServiceState.disconnected);
      return ReturnResultError(
        '[${ConnectionFailureCategory.coreNotRunning.label}] '
        '核心重载失败，已停止，未显示已连接: ${error.message}',
      );
    }
    _coreStartedByThisProcess = true;
    if (generation != _generation) {
      _validating = false;
      return ReturnResultError('[已取消] 连接被取消，未显示已连接');
    }
    return _validateAndFinish(generation);
  }

  static Future<ReturnResultError?> stop() async {
    // Invalidate any in-flight validation so it cannot flip the state
    // back to connected after the user stopped.
    _generation++;
    _validating = false;
    final error = await FlutterVpnService.stop();
    await usque.stop();
    _setState(FlutterVpnServiceState.disconnected);
    await _applyAutoSystemProxy(false);
    return error == null ? null : convertErr(error);
  }
}
