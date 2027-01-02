// Home statistics: official sing-box clash_api /connections shape,
// locally derived speed, locally timed runtime. Samples are
// self-made in the exact official shape (sing-box
// experimental/clashapi/connections.go connectionsSnapshot) — no
// user subscription data.
import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/utils/connections_stats.dart';
import 'package:karing/screens/net_connections_screen.dart';

Map<String, dynamic> officialSnapshot({
  int uploadTotal = 123456,
  int downloadTotal = 7890123,
  int memory = 45678901,
  List<dynamic>? connections,
}) {
  return {
    'downloadTotal': downloadTotal,
    'uploadTotal': uploadTotal,
    'connections':
        connections ??
        [
          {
            'id': 'conn-1',
            'metadata': {
              'network': 'tcp',
              'type': 'tun/tun-in',
              'sourceIP': '172.19.0.2',
              'destinationIP': '142.250.0.1',
              'sourcePort': '54321',
              'destinationPort': '443',
              'host': 'www.youtube.com',
              'dnsMode': 'normal',
              'processPath': 'com.example.app',
            },
            'upload': 2048,
            'download': 1048576,
            'start': '2027-01-02T03:04:05.123456789+08:00',
            'chains': ['node-a', 'urltest'],
            'rule': 'domain_suffix=youtube.com => route',
            'rulePayload': '',
          },
          {
            'id': 'conn-2',
            'metadata': {
              'network': 'udp',
              'type': 'mixed/mixed-in',
              'sourceIP': '127.0.0.1',
              'destinationIP': '8.8.8.8',
              'sourcePort': '5353',
              'destinationPort': '53',
              'host': '',
              'dnsMode': 'normal',
              'processPath': '',
            },
            'upload': 512,
            'download': 1024,
            'start': '2027-01-02T03:04:06+08:00',
            'chains': ['direct'],
            'rule': 'final',
            'rulePayload': '',
          },
        ],
    'memory': memory,
  };
}

void main() {
  group('ConnectionsStats.fromJson (official shape)', () {
    test('parses totals, connection count and memory', () {
      final stats = ConnectionsStats.fromJson(officialSnapshot());
      expect(stats.uploadTotal, 123456);
      expect(stats.downloadTotal, 7890123);
      expect(stats.connectionCount, 2);
      expect(stats.memory, 45678901);
    });

    test('empty connections list is a real zero count', () {
      final stats = ConnectionsStats.fromJson(
        officialSnapshot(connections: []),
      );
      expect(stats.connectionCount, 0);
      expect(stats.downloadTotal, 7890123);
    });

    test('null connections (Go nil slice) is a real zero count', () {
      final map = officialSnapshot()..['connections'] = null;
      expect(ConnectionsStats.fromJson(map).connectionCount, 0);
    });

    test('missing totals throw instead of fabricating zeros', () {
      final noDownload = officialSnapshot()..remove('downloadTotal');
      expect(
        () => ConnectionsStats.fromJson(noDownload),
        throwsFormatException,
      );
      final noUpload = officialSnapshot()..remove('uploadTotal');
      expect(() => ConnectionsStats.fromJson(noUpload), throwsFormatException);
      final noMemory = officialSnapshot()..remove('memory');
      expect(() => ConnectionsStats.fromJson(noMemory), throwsFormatException);
      final noConnections = officialSnapshot()..remove('connections');
      expect(
        () => ConnectionsStats.fromJson(noConnections),
        throwsFormatException,
      );
    });

    test('modified-core private shape without official fields throws', () {
      // The old stub path produced exactly this failure mode: empty /
      // private fields parsed as all-zero stats.
      expect(
        () => ConnectionsStats.fromJson({
          'startTime': '2027-01-02T03:04:05+08:00',
          'downloadTotalDirect': 1,
          'uploadSpeed': 2,
          'connectionsInCount': 3,
        }),
        throwsFormatException,
      );
      expect(() => ConnectionsStats.fromJson({}), throwsFormatException);
    });
  });

  group('TrafficSpeedTracker', () {
    ConnectionsStats stats(int up, int down) => ConnectionsStats(
      uploadTotal: up,
      downloadTotal: down,
      connectionCount: 0,
      memory: 0,
    );
    final t0 = DateTime(2027, 1, 2, 3, 0, 0);

    test('first sample speed is unknown, not zero', () {
      final tracker = TrafficSpeedTracker();
      final speed = tracker.addSample(stats(1000, 2000), t0);
      expect(speed.uploadPerSecond, isNull);
      expect(speed.downloadPerSecond, isNull);
    });

    test('speed is totals delta over elapsed time', () {
      final tracker = TrafficSpeedTracker();
      tracker.addSample(stats(1000, 2000), t0);
      final speed = tracker.addSample(
        stats(3000, 12000),
        t0.add(const Duration(seconds: 2)),
      );
      expect(speed.uploadPerSecond, 1000);
      expect(speed.downloadPerSecond, 5000);
    });

    test('idle interval is a real zero speed', () {
      final tracker = TrafficSpeedTracker();
      tracker.addSample(stats(1000, 2000), t0);
      final speed = tracker.addSample(
        stats(1000, 2000),
        t0.add(const Duration(seconds: 1)),
      );
      expect(speed.uploadPerSecond, 0);
      expect(speed.downloadPerSecond, 0);
    });

    test(
      'totals going backwards means core restart: unknown + re-baseline',
      () {
        final tracker = TrafficSpeedTracker();
        tracker.addSample(stats(100000, 200000), t0);
        final restarted = tracker.addSample(
          stats(500, 900),
          t0.add(const Duration(seconds: 1)),
        );
        expect(restarted.uploadPerSecond, isNull);
        expect(restarted.downloadPerSecond, isNull);
        // Next sample measures from the new baseline.
        final speed = tracker.addSample(
          stats(1500, 2900),
          t0.add(const Duration(seconds: 2)),
        );
        expect(speed.uploadPerSecond, 1000);
        expect(speed.downloadPerSecond, 2000);
      },
    );

    test('zero elapsed time does not divide by zero or lose baseline', () {
      final tracker = TrafficSpeedTracker();
      tracker.addSample(stats(1000, 2000), t0);
      final same = tracker.addSample(stats(9999, 9999), t0);
      expect(same.uploadPerSecond, isNull);
      expect(same.downloadPerSecond, isNull);
      final speed = tracker.addSample(
        stats(2000, 4000),
        t0.add(const Duration(seconds: 1)),
      );
      expect(speed.uploadPerSecond, 1000);
      expect(speed.downloadPerSecond, 2000);
    });

    test('reset makes the next sample a first sample again', () {
      final tracker = TrafficSpeedTracker();
      tracker.addSample(stats(1000, 2000), t0);
      tracker.reset();
      final speed = tracker.addSample(
        stats(3000, 6000),
        t0.add(const Duration(seconds: 1)),
      );
      expect(speed.uploadPerSecond, isNull);
    });
  });

  group('CoreRuntimeTracker + formatRuntimeDuration', () {
    final t0 = DateTime(2027, 1, 2, 3, 0, 0);

    test('counts from entering connected, clears on disconnected', () {
      final tracker = CoreRuntimeTracker();
      expect(tracker.elapsed(t0), isNull);
      tracker.observe(
        running: true,
        disconnected: false,
        startedByThisProcess: true,
        now: t0,
      );
      expect(tracker.isObservationStart, isFalse);
      expect(
        tracker.elapsed(t0.add(const Duration(seconds: 3661))),
        const Duration(seconds: 3661),
      );
      // Re-observing connected does not restart the clock.
      tracker.observe(
        running: true,
        disconnected: false,
        startedByThisProcess: true,
        now: t0.add(const Duration(minutes: 5)),
      );
      expect(
        tracker.elapsed(t0.add(const Duration(minutes: 6))),
        const Duration(minutes: 6),
      );
      tracker.observe(
        running: false,
        disconnected: true,
        startedByThisProcess: false,
        now: t0.add(const Duration(minutes: 7)),
      );
      expect(tracker.elapsed(t0.add(const Duration(minutes: 8))), isNull);
    });

    test('already-running core at app start is an observation start', () {
      final tracker = CoreRuntimeTracker();
      tracker.observe(
        running: true,
        disconnected: false,
        startedByThisProcess: false,
        now: t0,
      );
      expect(tracker.isObservationStart, isTrue);
      expect(
        tracker.elapsed(t0.add(const Duration(seconds: 90))),
        const Duration(seconds: 90),
      );
    });

    test('formats h:mm:ss', () {
      expect(formatRuntimeDuration(Duration.zero), '0:00:00');
      expect(formatRuntimeDuration(const Duration(seconds: 5)), '0:00:05');
      expect(formatRuntimeDuration(const Duration(seconds: 65)), '0:01:05');
      expect(formatRuntimeDuration(const Duration(seconds: 3661)), '1:01:01');
      expect(
        formatRuntimeDuration(
          const Duration(hours: 27, minutes: 3, seconds: 9),
        ),
        '27:03:09',
      );
      expect(formatRuntimeDuration(const Duration(seconds: -5)), '0:00:00');
    });
  });

  group('Connections list mapping (official connections array)', () {
    test('maps metadata/chains/rule/start/upload/download', () {
      final con = Connections()..fromJson(officialSnapshot(), true);
      expect(con.downloadTotal, 7890123);
      expect(con.uploadTotal, 123456);
      expect(con.memory, 45678901);
      expect(con.connectionsInCount, 2);
      expect(con.connectionsIn, hasLength(2));
      final first = con.connectionsIn.first;
      expect(first.id, 'conn-1');
      expect(first.upload, 2048);
      expect(first.download, 1048576);
      expect(first.chains, ['node-a', 'urltest']);
      expect(first.rule, contains('youtube.com'));
      expect(first.metadata.host, 'www.youtube.com');
      expect(first.metadata.network, 'tcp');
      expect(first.metadata.sourceIP, '172.19.0.2');
      expect(first.metadata.sourcePort, '54321');
      expect(first.metadata.destinationIP, '142.250.0.1');
      expect(first.metadata.destinationPort, '443');
      expect(first.start.year, 2027);
      // No outbound list in the official snapshot: honestly empty.
      expect(con.connectionsOut, isEmpty);
      expect(con.connectionsOutCount, 0);
    });

    test('tolerates numeric ports and missing start without crashing', () {
      final map = officialSnapshot(
        connections: [
          {
            'id': 'x',
            'metadata': {'network': 'tcp', 'sourcePort': 1234},
            'upload': 1,
            'download': 2,
            'chains': ['direct'],
            'rule': 'final',
          },
        ],
      );
      final con = Connections()..fromJson(map, true);
      expect(con.connectionsIn.single.metadata.sourcePort, '1234');
      expect(con.connectionsInCount, 1);
    });
  });
}
