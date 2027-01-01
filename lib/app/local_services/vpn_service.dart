// VPN orchestration: settings + subscriptions + diversion rules ->
// official sing-box config file -> native vpn_service start/stop.
//
// If the native side is not ready, start/reload return its explicit
// error and the state stays disconnected/invalid. This layer never
// reports "connected" on its own authority.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:karing/app/modules/server_manager.dart';
import 'package:karing/app/modules/setting_manager.dart';
import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/clash_api.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';
import 'package:karing/app/utils/singbox_outbound.dart';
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
    if (_state == state) return;
    _state = state;
    for (final callback in List.of(onEventStateChanged)) {
      callback(state, const {});
    }
  }

  static Future<FlutterVpnServiceState> getState() async {
    final state = await FlutterVpnService.getState();
    // The skeleton native side reports invalid; only trust a real
    // connected/connecting report, and keep our own disconnected state
    // when we have never started.
    if (state != FlutterVpnServiceState.invalid ||
        _state == FlutterVpnServiceState.connected) {
      _setState(state);
    }
    return _state;
  }

  static Future<bool> getStarted() async {
    return await getState() == FlutterVpnServiceState.connected;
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

  static Future<bool> getSystemProxyEnable() => ProxyManager.isEnabled();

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

  static Future<void> prepareFiles() async {
    if (_configPath.isNotEmpty) {
      final dir = File(_configPath).parent;
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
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
    s.logLevel = setting.dev.logLevel;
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
    // Real-site probe: a legacy generate_204 setting is upgraded, a
    // user-chosen real URL is respected.
    s.urlTestUrl =
        setting.urlTest.isEmpty || setting.urlTest.contains('generate_204')
        ? kRealSiteUrlTestUrl
        : setting.urlTest;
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
    options.allOutboundsTags = nodeTags;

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
      nodeTags,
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
    config.route = SingboxConfigBuilder.route(
      '',
      '',
      '',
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
    return null;
  }

  static Future<ReturnResultError?> start(Duration timeout) async {
    if (_configPath.isEmpty) {
      return ReturnResultError(
        'core config has not been generated yet (setServer not called)',
      );
    }
    _setState(FlutterVpnServiceState.connecting);
    final error = await FlutterVpnService.start(
      configPath: _configPath,
      tunMode: _tunMode,
      timeout: timeout,
    );
    if (error != null) {
      _setState(FlutterVpnServiceState.disconnected);
      return convertErr(error);
    }
    _setState(FlutterVpnServiceState.connected);
    return null;
  }

  static Future<ReturnResultError?> reload(Duration timeout) async {
    if (_configPath.isEmpty) {
      return ReturnResultError(
        'core config has not been generated yet (setServer not called)',
      );
    }
    final error = await FlutterVpnService.reload(
      configPath: _configPath,
      tunMode: _tunMode,
      timeout: timeout,
    );
    if (error != null) {
      // Do not keep showing connected if the core rejected the reload.
      _setState(FlutterVpnServiceState.disconnected);
      return convertErr(error);
    }
    _setState(FlutterVpnServiceState.connected);
    return null;
  }

  static Future<ReturnResultError?> stop() async {
    final error = await FlutterVpnService.stop();
    _setState(FlutterVpnServiceState.disconnected);
    return error == null ? null : convertErr(error);
  }
}
