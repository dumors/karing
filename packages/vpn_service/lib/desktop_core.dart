// Desktop core process management (Windows first; Linux/macOS share
// the same code path so it is testable off Windows).
//
// The official sing-box binary ships next to the app as
// core/sing-box.exe (Windows) / core/sing-box. EasyLink runs it as a
// child process with the generated config: system-proxy mode needs
// no admin rights; TUN mode additionally needs wintun.dll next to
// the core and an elevated app (the UI already warns about admin).
// Nothing here fakes state: "connected" means the child process is
// alive and logged "sing-box started".
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:vpn_service/state.dart';

class DesktopCore {
  DesktopCore._();

  static Process? _process;
  static bool _exited = true;
  static final List<String> _logLines = [];
  static const int _maxLogLines = 2000;
  static final StreamController<FlutterVpnServiceState> _stateController =
      StreamController<FlutterVpnServiceState>.broadcast();

  /// Test hook: explicit core binary path.
  static String? corePathOverride;

  /// Test hook: force the platform-channel path (validation tests
  /// mock the native channel on a Linux host) or force desktop.
  static bool? enabledOverride;

  /// Test hook: override the Windows elevation probe.
  static bool? elevatedOverride;

  static bool get isDesktop =>
      enabledOverride ??
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  static Stream<FlutterVpnServiceState> get onStateChanged =>
      _stateController.stream;

  static FlutterVpnServiceState get state => (_process != null && !_exited)
      ? FlutterVpnServiceState.connected
      : FlutterVpnServiceState.disconnected;

  static String get _coreFileName =>
      Platform.isWindows ? 'sing-box.exe' : 'sing-box';

  /// Locate the bundled official sing-box binary.
  static String? locateCore() {
    final candidates = <String>[];
    if (corePathOverride != null && corePathOverride!.isNotEmpty) {
      candidates.add(corePathOverride!);
    }
    final env = Platform.environment['EASYLINK_SING_BOX'];
    if (env != null && env.isNotEmpty) candidates.add(env);
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final sep = Platform.pathSeparator;
    candidates.addAll([
      '$exeDir${sep}core$sep$_coreFileName',
      '$exeDir$sep$_coreFileName',
      // Dev layout: flutter run from the repo, core built by CI script.
      '${Directory.current.path}${sep}core$sep$_coreFileName',
    ]);
    for (final candidate in candidates) {
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  static void _appendLog(String chunk) {
    for (final line in const LineSplitter().convert(chunk)) {
      if (line.trim().isEmpty) continue;
      _logLines.add(line);
      if (_logLines.length > _maxLogLines) {
        _logLines.removeRange(0, _logLines.length - _maxLogLines);
      }
    }
  }

  /// Whether this process runs elevated on Windows (`net session`
  /// only succeeds from an elevated prompt). False off Windows.
  static bool isWindowsElevated() {
    if (elevatedOverride != null) return elevatedOverride!;
    if (!Platform.isWindows) return false;
    try {
      return Process.runSync('net', ['session']).exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// TUN preflight, checked BEFORE launching the core so the user
  /// gets the real reason instead of sing-box's wintun adapter
  /// failure buried in the core log. Original Karing runs TUN via
  /// an authorized privileged service, so its GUI needs no admin;
  /// this fork runs the core as a child process, so TUN requires
  /// the app itself to be elevated. Returns null when TUN may
  /// start. Pure function for unit tests.
  static String? tunPreflightError({
    required bool isWindows,
    required bool tunMode,
    required bool elevated,
    required bool wintunPresent,
  }) {
    if (!tunMode || !isWindows) return null;
    if (!wintunPresent) {
      return 'TUN mode needs wintun.dll next to sing-box.exe, which '
          'is missing in this package. Use system-proxy mode '
          '(TUN off) instead. The core was NOT started.';
    }
    if (!elevated) {
      return 'TUN mode on Windows needs administrator rights. '
          'Right-click EasyLink and choose "Run as administrator", '
          'or use system-proxy mode (TUN off), which needs no '
          'admin. The core was NOT started.';
    }
    return null;
  }

  static String logTail({int maxLines = 40}) {
    if (_logLines.isEmpty) return '';
    final start = _logLines.length > maxLines ? _logLines.length - maxLines : 0;
    return _logLines.sublist(start).join('\n');
  }

  /// Start the core. Returns an error message, or null once the core
  /// has actually started (log line seen, process alive).
  static Future<String?> start({
    required String configPath,
    required bool tunMode,
    required Duration timeout,
  }) async {
    if (_process != null && !_exited) {
      await stop();
    }
    if (!File(configPath).existsSync()) {
      return 'core config not found: $configPath';
    }
    final core = locateCore();
    if (core == null) {
      return 'sing-box core binary not found next to the app '
          '(expected core/$_coreFileName). The core was NOT started.';
    }
    if (tunMode && Platform.isWindows) {
      final wintun = File(
        '${File(core).parent.path}${Platform.pathSeparator}wintun.dll',
      );
      final preflight = tunPreflightError(
        isWindows: true,
        tunMode: true,
        elevated: isWindowsElevated(),
        wintunPresent: wintun.existsSync(),
      );
      if (preflight != null) return preflight;
    }
    _logLines.clear();
    _appendLog('--- EasyLink core start: $core run -c $configPath ---');
    final Process process;
    try {
      process = await Process.start(core, [
        'run',
        '-c',
        configPath,
      ], workingDirectory: File(configPath).parent.path);
    } catch (e) {
      return 'failed to launch sing-box core ($core): $e';
    }
    _process = process;
    _exited = false;
    process.stdout.transform(utf8.decoder).listen(_appendLog, onError: (_) {});
    process.stderr.transform(utf8.decoder).listen(_appendLog, onError: (_) {});
    unawaited(
      process.exitCode.then((code) {
        _exited = true;
        _appendLog('--- sing-box exited with code $code ---');
        if (identical(_process, process)) {
          _stateController.add(FlutterVpnServiceState.disconnected);
        }
      }),
    );

    final deadline = DateTime.now().add(
      timeout < const Duration(seconds: 5)
          ? const Duration(seconds: 5)
          : timeout,
    );
    while (DateTime.now().isBefore(deadline)) {
      if (_exited) {
        return 'sing-box core exited during startup:\n${logTail(maxLines: 20)}';
      }
      if (_logLines.any((l) => l.contains('sing-box started'))) {
        _stateController.add(FlutterVpnServiceState.connected);
        return null;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await stop();
    return 'sing-box core did not report started within '
        '${timeout.inSeconds}s:\n${logTail(maxLines: 20)}';
  }

  static Future<String?> stop() async {
    final process = _process;
    _process = null;
    if (process == null || _exited) {
      _exited = true;
      return null;
    }
    process.kill();
    try {
      await process.exitCode.timeout(const Duration(seconds: 3));
    } catch (_) {
      process.kill(ProcessSignal.sigkill);
    }
    _exited = true;
    _stateController.add(FlutterVpnServiceState.disconnected);
    return null;
  }

  static Future<String?> reload({
    required String configPath,
    required bool tunMode,
    required Duration timeout,
  }) async {
    await stop();
    return start(configPath: configPath, tunMode: tunMode, timeout: timeout);
  }

  /// Windows firewall allow rule for the core/app ports. Best effort:
  /// adding rules needs admin; failure is returned, callers log/ignore.
  static Future<String?> firewallAddPorts(
    List<int> ports,
    String exeName,
  ) async {
    if (!Platform.isWindows) {
      return 'firewall rules are only managed on Windows in this build';
    }
    final core = locateCore();
    final program = core ?? exeName;
    for (final port in ports) {
      final result = await Process.run('netsh', [
        'advfirewall',
        'firewall',
        'add',
        'rule',
        'name=EasyLink $port',
        'dir=in',
        'action=allow',
        'protocol=TCP',
        'localport=$port',
        'program=$program',
      ]);
      if (result.exitCode != 0) {
        return 'netsh firewall rule for port $port failed '
            '(admin required?): ${result.stdout} ${result.stderr}';
      }
    }
    return null;
  }
}
