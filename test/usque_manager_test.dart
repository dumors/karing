// UsqueManager hosting tests with a fake usque process. The fake
// socks mode binds a REAL local SOCKS5 server (greeting + CONNECT
// to a local echo server), so readiness probing and exit traffic
// go through real sockets — only the MASQUE tunnel itself is fake.
// All credentials/configs here are synthetic.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/modules/usque_manager.dart';

class FakeProcess implements Process {
  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _exit = Completer<int>();
  bool killed = false;

  @override
  Stream<List<int>> get stdout => _stdout.stream;
  @override
  Stream<List<int>> get stderr => _stderr.stream;
  @override
  Future<int> get exitCode => _exit.future;
  @override
  int get pid => 4242;
  @override
  IOSink get stdin => throw UnimplementedError();

  void out(String line) {
    if (!_stdout.isClosed) _stdout.add(utf8.encode('$line\n'));
  }

  void err(String line) {
    if (!_stderr.isClosed) _stderr.add(utf8.encode('$line\n'));
  }

  void exit(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
    unawaited(_stdout.close());
    unawaited(_stderr.close());
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    exit(-15);
    return true;
  }
}

/// Minimal SOCKS5 server: greeting + CONNECT (IPv4) + relay.
Future<ServerSocket> startFakeSocks(int port) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
  server.listen((client) {
    var stage = 0;
    Socket? upstream;
    client.listen(
      (data) async {
        if (stage == 0) {
          client.add([0x05, 0x00]);
          stage = 1;
          return;
        }
        if (stage == 1) {
          // VER CMD RSV ATYP(1) addr4 port2
          final addr = data.sublist(4, 8).join('.');
          final targetPort = (data[8] << 8) | data[9];
          upstream = await Socket.connect(addr, targetPort);
          client.add([0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0]);
          stage = 2;
          upstream!.listen(client.add, onDone: client.destroy);
          return;
        }
        upstream?.add(data);
      },
      onDone: () => upstream?.destroy(),
      onError: (_) => upstream?.destroy(),
    );
  });
  return server;
}

class FakeUsque {
  int registerCalls = 0;
  int socksCalls = 0;
  int bindConflictsLeft = 0;
  bool crashAfterReady = false;
  final List<List<String>> calls = [];
  final List<ServerSocket> servers = [];
  final List<FakeProcess> processes = [];

  Future<Process> start(
    String exe,
    List<String> args, {
    String? workingDirectory,
  }) async {
    calls.add(args);
    final process = FakeProcess();
    processes.add(process);
    final configPath = args[args.indexOf('-c') + 1];
    if (args.contains('register')) {
      registerCalls++;
      // Simulate usque echoing sensitive material to stdout.
      process.out(
        'registering private_key=SYNTHETICPRIVATEKEY0123456789abcdef '
        'access_token=SYNTHETICTOKEN0123456789abcdef0123456789',
      );
      await File(configPath).writeAsString(
        json.encode({
          'private_key': 'synthetic-private',
          'access_token': 'synthetic-token',
          'endpoint_v4': '162.159.198.1',
          'ipv4': '172.16.0.2',
        }),
      );
      process.out('Successful registration');
      process.exit(0);
      return process;
    }
    // socks mode
    socksCalls++;
    final port = int.parse(args[args.indexOf('-p') + 1]);
    if (bindConflictsLeft > 0) {
      bindConflictsLeft--;
      process.err('listen tcp 127.0.0.1:$port: bind: address already in use');
      process.exit(1);
      return process;
    }
    final server = await startFakeSocks(port);
    servers.add(server);
    process.out('SOCKS5 proxy listening on 127.0.0.1:$port');
    unawaited(process.exitCode.then((_) => server.close()));
    if (crashAfterReady) {
      Future.delayed(const Duration(milliseconds: 250), () {
        process.err('quic connection lost');
        process.exit(1);
      });
    }
    return process;
  }

  Future<void> dispose() async {
    for (final server in servers) {
      await server.close();
    }
  }
}

void main() {
  late Directory tmp;
  late FakeUsque fake;
  late File fakeExe;

  UsqueManager manager({
    List<Duration> restartDelays = const [Duration(milliseconds: 30)],
    UsquePortPicker? portPicker,
  }) => UsqueManager(
    starter: fake.start,
    exeResolver: () async => fakeExe.path,
    configDirResolver: (team) async => '${tmp.path}/${team ? 'team' : 'free'}',
    portPicker: portPicker,
    readinessTimeout: const Duration(seconds: 3),
    restartDelays: restartDelays,
  );

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('usque-test');
    fake = FakeUsque();
    fakeExe = File('${tmp.path}/libusque.so');
    await fakeExe.writeAsString('fake');
  });

  tearDown(() async {
    await fake.dispose();
    await tmp.delete(recursive: true);
  });

  test('register free once; already registered is a no-op', () async {
    final m = manager();
    expect(await m.register(team: false), isNull);
    expect(await m.isRegistered(team: false), isTrue);
    expect(await m.register(team: false), isNull);
    expect(fake.registerCalls, 1);
    // Credentials echoed by the process never reach the log ring.
    final log = m.logTail.join('\n');
    expect(log, isNot(contains('SYNTHETICPRIVATEKEY')));
    expect(log, isNot(contains('SYNTHETICTOKEN')));
    expect(log, contains('<redacted>'));
  });

  test('team register passes --jwt and never logs it', () async {
    final m = manager();
    const jwt = 'eyJhbGciOiJIUzI1NiJ9.eyJ0ZWFtIjoiZHVtb3JzIn0.signaturepart';
    expect(await m.register(team: true, jwt: jwt), isNull);
    final args = fake.calls.single;
    expect(
      args,
      containsAllInOrder(['register', '-n', 'EasyLink', '--jwt', jwt]),
    );
    expect(m.logTail.join('\n'), isNot(contains(jwt)));
    expect(await m.isRegistered(team: true), isTrue);
    // Team without jwt is refused before spawning anything
    // (fresh config dir: already-registered would be a no-op).
    await Directory('${tmp.path}/team').delete(recursive: true);
    final callsBefore = fake.calls.length;
    expect(await manager().register(team: true), contains('缺少登录令牌'));
    expect(fake.calls.length, callsBefore);
  });

  test('unregistered ensureRunning fails honestly, no process', () async {
    final m = manager();
    final result = await m.ensureRunning(team: false);
    expect(result.port, isNull);
    expect(result.error, contains('未注册'));
    expect(fake.socksCalls, 0);
    expect(m.running, isFalse);
  });

  test('socks exit serves a real CONNECT request; stop cleans up', () async {
    // Echo server = the "website" behind the MASQUE exit.
    final echo = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(echo.close);
    echo.listen((socket) {
      socket.listen((data) => socket.add(data));
    });

    final m = manager();
    await m.register(team: false);
    final result = await m.ensureRunning(team: false);
    expect(result.error, isNull);
    final port = result.port!;
    expect(m.running, isTrue);
    // Second ensure is a no-op on the same port.
    expect((await m.ensureRunning(team: false)).port, port);
    expect(fake.socksCalls, 1);

    // SOCKS5 CONNECT to the echo server through the exit port.
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
    addTearDown(socket.destroy);
    final received = <int>[];
    final done = Completer<void>();
    socket.listen((data) {
      received.addAll(data);
      // 2 greeting + 10 CONNECT reply + 4 echo bytes.
      if (received.length >= 16 && !done.isCompleted) done.complete();
    });
    socket.add([0x05, 0x01, 0x00]);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    socket.add([
      0x05,
      0x01,
      0x00,
      0x01,
      127,
      0,
      0,
      1,
      (echo.port >> 8) & 0xff,
      echo.port & 0xff,
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    socket.add(utf8.encode('ping'));
    await done.future.timeout(const Duration(seconds: 3));
    // 2 greeting + 10 connect reply + 4 echo (first 12+ bytes seen)
    expect(utf8.decode(received.sublist(received.length - 4)), 'ping');

    await m.stop();
    expect(m.running, isFalse);
    expect(fake.processes.last.killed, isTrue);
  });

  test('port conflict retries on a fresh port', () async {
    fake.bindConflictsLeft = 1;
    final ports = <int>[];
    final m = manager(
      portPicker: () async {
        final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final p = s.port;
        await s.close();
        ports.add(p);
        return p;
      },
    );
    await m.register(team: false);
    final result = await m.ensureRunning(team: false);
    expect(result.error, isNull);
    expect(fake.socksCalls, 2);
    expect(result.port, ports.last);
    expect(result.port, isNot(ports.first));
    await m.stop();
  });

  test('crash restarts on same port, budget exhausts with notice', () async {
    fake.crashAfterReady = true;
    final notices = <String>[];
    final m = manager(
      restartDelays: const [
        Duration(milliseconds: 30),
        Duration(milliseconds: 30),
      ],
    )..onNotice = notices.add;
    await m.register(team: false);
    final result = await m.ensureRunning(team: false);
    expect(result.error, isNull);
    final port = result.port!;
    // Initial + 2 restarts, each crashing ~250ms after ready.
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(fake.socksCalls, 3);
    expect(m.running, isFalse);
    expect(notices, hasLength(1));
    expect(notices.single, contains('MASQUE'));
    // Every restart reused the same port (config stays valid).
    final socksPorts = fake.calls
        .where((a) => a.contains('socks'))
        .map((a) => a[a.indexOf('-p') + 1])
        .toSet();
    expect(socksPorts, {'$port'});
    await m.stop();
  });

  test('config validity requires key/token/endpoint', () {
    expect(isValidUsqueConfig('{}'), isFalse);
    expect(isValidUsqueConfig('not json'), isFalse);
    expect(
      isValidUsqueConfig(
        '{"private_key":"k","access_token":"t","endpoint_v4":"1.2.3.4"}',
      ),
      isTrue,
    );
  });

  test('log redaction masks jwt and kv secrets', () {
    final line = redactUsqueLog(
      'jwt=eyJhbGciOiJIUzI1NiJ9.eyJhIjoxfQ.signature '
      'access_token: abcdef0123456789abcdef0123456789 '
      'endpoint 162.159.198.1 ok',
    );
    expect(line, isNot(contains('eyJ')));
    expect(line, isNot(contains('abcdef0123456789')));
    expect(line, contains('162.159.198.1'));
  });
}
