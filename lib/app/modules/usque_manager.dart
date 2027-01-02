// UsqueManager: hosts the usque (Cloudflare WARP MASQUE) child
// process and exposes it as a local SOCKS5 exit for sing-box.
//
// * Binary (packaged by CI, not downloaded at runtime): Android
//   nativeLibraryDir/libusque.so (Android 10+ only execs from the
//   native lib dir), Windows core/usque.exe next to the app.
// * Registration: `usque -c <config> register [--jwt <team-token>]`,
//   config.json in the app-private profile dir, separate free/team
//   configs. Already-registered configs are never re-registered.
// * Lifecycle: started when connecting (VPNService.setServer needs
//   the live port to emit the warp-masque socks outbound), stopped
//   on disconnect/exit, crash-restarted with a bounded budget on
//   the SAME port so the generated core config stays valid; a port
//   conflict moves to a fresh port and fires onPortChanged so the
//   caller reloads the config instead of pointing at a dead port.
// * Android loop safety: the child runs under the app UID, which
//   VpnServiceImpl disallows from the TUN, so usque's own QUIC to
//   Cloudflare never loops through the tunnel it feeds. Windows
//   TUN mode gets a process_name=usque.exe -> direct route rule.
// * Logs: ring buffer, credentials redacted before storage, so
//   diagnostics export can include the tail safely.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:karing/app/utils/log.dart';
import 'package:karing/app/utils/path_utils.dart';
import 'package:path/path.dart' as path;
import 'package:vpn_service/vpn_service.dart';

typedef UsqueProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      String? workingDirectory,
    });

typedef UsqueExeResolver = Future<String?> Function();
typedef UsqueConfigDirResolver = Future<String> Function(bool team);
typedef UsquePortPicker = Future<int> Function();

final RegExp _jwtPattern = RegExp(
  r'eyJ[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+',
);
final RegExp _kvSecret = RegExp(
  r'(private_key|access_token|token|secret|password|jwt|authorization)'
  r'(\s*[:=]\s*)\S+',
  caseSensitive: false,
);
final RegExp _longToken = RegExp(r'[A-Za-z0-9+/=_-]{40,}');

/// Redact one usque log line. Config credentials (private_key /
/// access_token), enrollment JWTs and long token runs never reach
/// the ring buffer, the UI or diagnostics.
String redactUsqueLog(String line) {
  var out = line.replaceAll(_jwtPattern, '<jwt>');
  out = out.replaceAllMapped(
    _kvSecret,
    (m) => '${m.group(1)}${m.group(2)}<redacted>',
  );
  out = out.replaceAllMapped(_longToken, (m) {
    final s = m.group(0)!;
    final mixed =
        s.contains(RegExp(r'[0-9]')) && s.contains(RegExp(r'[A-Za-z]'));
    return mixed ? '<token>' : s;
  });
  return out;
}

/// A usque config counts as registered only when it parses and
/// carries the fields socks mode needs. Existence alone is not
/// proof (a half-written register must not look registered).
bool isValidUsqueConfig(String content) {
  try {
    final decoded = json.decode(content);
    if (decoded is! Map) return false;
    final privateKey = decoded['private_key']?.toString() ?? '';
    final accessToken = decoded['access_token']?.toString() ?? '';
    final endpoint =
        decoded['endpoint_v4']?.toString() ??
        decoded['endpoint']?.toString() ??
        '';
    return privateKey.isNotEmpty &&
        accessToken.isNotEmpty &&
        endpoint.isNotEmpty;
  } on FormatException {
    return false;
  }
}

class UsqueManager {
  UsqueManager({
    UsqueProcessStarter? starter,
    UsqueExeResolver? exeResolver,
    UsqueConfigDirResolver? configDirResolver,
    UsquePortPicker? portPicker,
    this.readinessTimeout = const Duration(seconds: 10),
    this.restartDelays = const [
      Duration(seconds: 1),
      Duration(seconds: 3),
      Duration(seconds: 8),
      Duration(seconds: 20),
      Duration(seconds: 45),
    ],
  }) : _starter = starter ?? _defaultStarter,
       _exeResolver = exeResolver ?? _defaultExeResolver,
       _configDirResolver = configDirResolver ?? _defaultConfigDir,
       _portPicker = portPicker ?? _defaultPortPicker;

  static final UsqueManager instance = UsqueManager();

  final UsqueProcessStarter _starter;
  final UsqueExeResolver _exeResolver;
  final UsqueConfigDirResolver _configDirResolver;
  final UsquePortPicker _portPicker;
  final Duration readinessTimeout;

  /// Crash-restart budget: one restart per entry, then give up and
  /// report instead of crash-looping against Cloudflare.
  final List<Duration> restartDelays;

  Process? _process;
  int? _port;
  bool? _runningTeam;
  DateTime? _startedAt;
  int _consecutiveRestarts = 0;
  int _generation = 0;
  bool _stopping = false;

  /// True while a start attempt owns failure handling; the exit
  /// handler must not ALSO schedule a crash-restart then.
  bool _starting = false;
  String _lastError = '';
  final List<String> _logRing = [];
  static const int _logRingCap = 200;

  /// Fired when a restart had to move ports: the generated core
  /// config points at the old port and must be reloaded.
  void Function(int newPort)? onPortChanged;

  /// User-visible notice (crash budget exhausted, ...).
  void Function(String message)? onNotice;

  bool get running => _process != null && _port != null;
  int? get port => running ? _port : null;
  bool? get runningTeam => _runningTeam;
  int get consecutiveRestarts => _consecutiveRestarts;
  String get lastError => _lastError;
  List<String> get logTail => List.unmodifiable(_logRing);

  static Future<Process> _defaultStarter(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) => Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    mode: ProcessStartMode.normal,
  );

  static Future<String?> _defaultExeResolver() async {
    if (Platform.isAndroid) {
      final dir = await FlutterVpnService.getNativeLibraryDir();
      if (dir == null || dir.isEmpty) return null;
      return path.join(dir, 'libusque.so');
    }
    final exeDir = path.dirname(Platform.resolvedExecutable);
    if (Platform.isWindows) return path.join(exeDir, 'core', 'usque.exe');
    return path.join(exeDir, 'core', 'usque');
  }

  static Future<String> _defaultConfigDir(bool team) async {
    final profile = await PathUtils.profileDir();
    return path.join(profile, 'usque', team ? 'team' : 'free');
  }

  static Future<int> _defaultPortPicker() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  void _log(String line) {
    for (final part in line.split('\n')) {
      final trimmed = part.trimRight();
      if (trimmed.isEmpty) continue;
      _logRing.add(redactUsqueLog(trimmed));
      if (_logRing.length > _logRingCap) {
        _logRing.removeRange(0, _logRing.length - _logRingCap);
      }
    }
  }

  Future<File> _configFile(bool team) async =>
      File(path.join(await _configDirResolver(team), 'config.json'));

  /// True when a valid registration config exists on disk.
  Future<bool> isRegistered({required bool team}) async {
    try {
      final file = await _configFile(team);
      if (!await file.exists()) return false;
      return isValidUsqueConfig(await file.readAsString());
    } catch (_) {
      return false;
    }
  }

  /// Register (free, or team with the enrollment [jwt] from the
  /// existing team-login flow). Already registered -> no-op success
  /// unless [force]. Returns an error string or null.
  Future<String?> register({
    required bool team,
    String jwt = '',
    bool force = false,
  }) async {
    if (!force && await isRegistered(team: team)) return null;
    if (team && jwt.isEmpty) return '团队 MASQUE 注册缺少登录令牌，请先团队登录';
    final exe = await _exeResolver();
    if (exe == null || !await File(exe).exists()) {
      return '未找到 usque 二进制（${exe ?? '未知路径'}），本包可能未包含 MASQUE 引擎';
    }
    final config = await _configFile(team);
    await config.parent.create(recursive: true);
    // A stale invalid config would make register overwrite-or-fail
    // unpredictably; move it aside (never delete credentials
    // silently, keep one backup).
    if (await config.exists() && !await isRegistered(team: team)) {
      try {
        await config.rename('${config.path}.bak');
      } catch (_) {
        // register will overwrite; proceed
      }
    }
    _log('register ${team ? 'team' : 'free'} starting');
    final Process process;
    try {
      process = await _starter(exe, [
        '-c',
        config.path,
        'register',
        '-n',
        'EasyLink',
        if (team) ...['--jwt', jwt],
      ], workingDirectory: config.parent.path);
    } catch (e) {
      return 'usque 启动失败: $e';
    }
    final output = StringBuffer();
    final drained = <Future<void>>[];
    final subs = <StreamSubscription<dynamic>>[];
    for (final stream in [process.stdout, process.stderr]) {
      final done = Completer<void>();
      drained.add(done.future);
      subs.add(
        stream
            .transform(utf8.decoder)
            .listen(
              (chunk) {
                output.write(chunk);
                _log(chunk);
              },
              onError: (_) {},
              onDone: () {
                if (!done.isCompleted) done.complete();
              },
            ),
      );
    }
    int exitCode;
    try {
      exitCode = await process.exitCode.timeout(
        const Duration(seconds: 60),
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
      // Drain stdout/stderr before judging: exit can complete
      // before the last output chunks are delivered.
      await Future.wait(
        drained,
      ).timeout(const Duration(seconds: 2), onTimeout: () => []);
    } finally {
      for (final sub in subs) {
        await sub.cancel();
      }
    }
    if (exitCode != 0) {
      _lastError = 'usque register exit=$exitCode';
      final tail = redactUsqueLog(output.toString().trim());
      return 'MASQUE ${team ? '团队' : '免费'}注册失败（exit=$exitCode）'
          '${tail.isEmpty ? '' : '：${tail.split('\n').last}'}';
    }
    if (!await isRegistered(team: team)) {
      return 'MASQUE 注册完成但 config.json 无效，请重试';
    }
    _log('register ${team ? 'team' : 'free'} ok');
    return null;
  }

  /// Ensure the socks process is up for the [team]/free config.
  /// Returns the live local port, or an error (exit honestly
  /// absent; caller falls back to other exits, no squatting).
  Future<({int? port, String? error})> ensureRunning({
    required bool team,
  }) async {
    if (running && _runningTeam == team) return (port: _port, error: null);
    if (running) await stop();
    if (!await isRegistered(team: team)) {
      return (port: null, error: 'MASQUE ${team ? '团队' : '免费'}未注册（服务分流页可注册）');
    }
    final exe = await _exeResolver();
    if (exe == null || !await File(exe).exists()) {
      return (port: null, error: '未找到 usque 二进制，本包可能未包含 MASQUE 引擎');
    }
    _stopping = false;
    _consecutiveRestarts = 0;
    final config = await _configFile(team);
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      final port = await _portPicker();
      final error = await _startOnce(
        exe: exe,
        configPath: config.path,
        team: team,
        port: port,
      );
      if (error == null) return (port: _port, error: null);
      lastError = error;
      // Only a bind conflict is worth an immediate new-port retry;
      // other failures (bad config, network) would just repeat.
      if (!_looksLikeBindConflict(error)) break;
      _log('port $port conflict, retrying with a fresh port');
    }
    _lastError = '$lastError';
    return (port: null, error: 'MASQUE 启动失败: $lastError');
  }

  bool _looksLikeBindConflict(String error) {
    final lower = error.toLowerCase();
    return lower.contains('address already in use') ||
        lower.contains('bind') ||
        lower.contains('only one usage') ||
        lower.contains('端口');
  }

  /// Start once on [port]; null on ready, error string otherwise.
  Future<String?> _startOnce({
    required String exe,
    required String configPath,
    required bool team,
    required int port,
  }) async {
    final generation = ++_generation;
    _starting = true;
    final Process process;
    try {
      process = await _starter(exe, [
        '-c',
        configPath,
        'socks',
        '-b',
        '127.0.0.1',
        '-p',
        '$port',
      ], workingDirectory: path.dirname(configPath));
    } catch (e) {
      _starting = false;
      return 'usque 启动失败: $e';
    }
    _process = process;
    _port = port;
    _runningTeam = team;
    _startedAt = DateTime.now();
    _log('socks starting on 127.0.0.1:$port (${team ? 'team' : 'free'})');
    process.stdout.transform(utf8.decoder).listen(_log, onError: (_) {});
    process.stderr.transform(utf8.decoder).listen(_log, onError: (_) {});
    unawaited(
      process.exitCode.then((code) => _onProcessExit(generation, code)),
    );
    final ready = await _waitSocksReady(port, process);
    _starting = false;
    if (!ready) {
      final tail = _logRing.isEmpty ? '' : _logRing.last;
      if (generation == _generation) {
        _process = null;
        _port = null;
        _runningTeam = null;
      }
      process.kill(ProcessSignal.sigkill);
      return tail.isEmpty ? 'SOCKS 端口 $port 未就绪' : tail;
    }
    _log('socks ready on 127.0.0.1:$port');
    return null;
  }

  /// SOCKS5 greeting probe: proves the listener is really usque's
  /// SOCKS server, not just any process holding the port.
  Future<bool> _waitSocksReady(int port, Process process) async {
    final deadline = DateTime.now().add(readinessTimeout);
    var exited = false;
    unawaited(process.exitCode.then((_) => exited = true));
    while (DateTime.now().isBefore(deadline)) {
      if (exited) return false;
      Socket? socket;
      try {
        socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          port,
          timeout: const Duration(seconds: 1),
        );
        socket.add([0x05, 0x01, 0x00]); // VER, NMETHODS, NO-AUTH
        await socket.flush();
        final reply = await socket.first.timeout(const Duration(seconds: 1));
        if (reply.length >= 2 && reply[0] == 0x05 && reply[1] == 0x00) {
          return true;
        }
      } catch (_) {
        // not up yet
      } finally {
        socket?.destroy();
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    return false;
  }

  void _onProcessExit(int generation, int code) {
    if (generation != _generation) return; // superseded / stopped
    if (_starting) return; // the start attempt owns this failure
    final wasRunning = _process != null;
    _process = null;
    final port = _port;
    final team = _runningTeam;
    _log('socks exited code=$code');
    if (_stopping || !wasRunning || port == null || team == null) {
      _port = null;
      _runningTeam = null;
      return;
    }
    // A long stable run earns a fresh restart budget.
    final startedAt = _startedAt;
    if (startedAt != null &&
        DateTime.now().difference(startedAt) > const Duration(seconds: 60)) {
      _consecutiveRestarts = 0;
    }
    _scheduleRestart(port: port, team: team, code: code);
  }

  void _scheduleRestart({
    required int port,
    required bool team,
    required int code,
  }) {
    if (_consecutiveRestarts >= restartDelays.length) {
      _port = null;
      _runningTeam = null;
      _lastError = 'usque 连续崩溃 $code，已停止自动重启';
      Log.w('usque crash budget exhausted: $_lastError');
      onNotice?.call('MASQUE 出口反复崩溃，已自动停用并退回其他出口');
      return;
    }
    final delay = restartDelays[_consecutiveRestarts];
    _consecutiveRestarts++;
    _log(
      'restarting in ${delay.inMilliseconds}ms '
      '(attempt $_consecutiveRestarts/${restartDelays.length})',
    );
    final restartGeneration = _generation;
    unawaited(() async {
      await Future<void>.delayed(delay);
      if (_stopping || restartGeneration != _generation) return;
      final exe = await _exeResolver();
      if (exe == null) return;
      final config = await _configFile(team);
      // Same port first: the generated core config stays valid.
      var error = await _startOnce(
        exe: exe,
        configPath: config.path,
        team: team,
        port: port,
      );
      if (error != null && _looksLikeBindConflict(error)) {
        final newPort = await _portPicker();
        error = await _startOnce(
          exe: exe,
          configPath: config.path,
          team: team,
          port: newPort,
        );
        if (error == null) {
          _log('port moved $port -> $newPort, config reload needed');
          onPortChanged?.call(newPort);
          return;
        }
      }
      if (error != null) {
        _lastError = error;
        _log('restart failed: $error');
        // Count the failed restart against the same budget.
        if (!_stopping) {
          _scheduleRestart(port: port, team: team, code: -1);
        }
      }
    }());
  }

  /// Stop the child (disconnect / app exit). Idempotent.
  Future<void> stop() async {
    _stopping = true;
    _generation++;
    final process = _process;
    _process = null;
    _port = null;
    _runningTeam = null;
    if (process == null) return;
    _log('socks stopping');
    process.kill(ProcessSignal.sigterm);
    try {
      await process.exitCode.timeout(const Duration(seconds: 3));
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      try {
        await process.exitCode.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        // Nothing more we can do; OS reaps on app exit.
      }
    }
  }
}
