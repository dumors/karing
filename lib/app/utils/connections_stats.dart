// Home-screen statistics from the OFFICIAL sing-box clash_api.
//
// Official GET /connections snapshot shape (sing-box
// experimental/clashapi/connections.go connectionsSnapshot):
//   {
//     "downloadTotal": <int>, "uploadTotal": <int>,
//     "connections": [ {id, metadata{...}, upload, download,
//                       start, chains, rule, rulePayload} ],
//     "memory": <int>
//   }
// There is NO startTime, NO direct/proxy traffic split, NO speed,
// NO memoryTotal/goroutines and NO in/out connection counts — those
// were modified-core private fields. Anything the official core does
// not report must surface as unknown ("—") in the UI, never as a
// fabricated 0. Speed is derived locally from consecutive totals;
// runtime is timed locally (see CoreRuntimeTracker).

/// Parsed official /connections snapshot (totals + count + memory).
class ConnectionsStats {
  final int uploadTotal;
  final int downloadTotal;
  final int connectionCount;
  final int memory;

  const ConnectionsStats({
    required this.uploadTotal,
    required this.downloadTotal,
    required this.connectionCount,
    required this.memory,
  });

  /// Strict parse: a snapshot missing the official fields is an
  /// error, not an all-zero reading. `connections` may be null
  /// (Go nil slice) which legitimately means zero connections.
  factory ConnectionsStats.fromJson(Map<String, dynamic> map) {
    int requireInt(String key) {
      final value = map[key];
      if (value is! num) {
        throw FormatException(
          'clash_api /connections: missing or non-numeric "$key" '
          '(got ${value.runtimeType}); not an official sing-box snapshot',
        );
      }
      return value.toInt();
    }

    if (!map.containsKey('connections')) {
      throw const FormatException(
        'clash_api /connections: missing "connections"; '
        'not an official sing-box snapshot',
      );
    }
    final connections = map['connections'];
    final int count;
    if (connections == null) {
      count = 0;
    } else if (connections is List) {
      count = connections.length;
    } else {
      throw FormatException(
        'clash_api /connections: "connections" is '
        '${connections.runtimeType}, expected a list',
      );
    }
    return ConnectionsStats(
      uploadTotal: requireInt('uploadTotal'),
      downloadTotal: requireInt('downloadTotal'),
      connectionCount: count,
      memory: requireInt('memory'),
    );
  }
}

/// Bytes/second in each direction. Null means unknown (first sample,
/// core restart, or zero-length interval) — display "—", not 0.
class TrafficSpeed {
  final double? uploadPerSecond;
  final double? downloadPerSecond;

  const TrafficSpeed({this.uploadPerSecond, this.downloadPerSecond});

  static const unknown = TrafficSpeed();
}

/// Derives speed from consecutive cumulative totals:
/// speed = (totals_now - totals_prev) / (t_now - t_prev).
class TrafficSpeedTracker {
  ConnectionsStats? _previous;
  DateTime? _previousAt;

  void reset() {
    _previous = null;
    _previousAt = null;
  }

  TrafficSpeed addSample(ConnectionsStats stats, DateTime now) {
    final previous = _previous;
    final previousAt = _previousAt;
    if (previous == null || previousAt == null) {
      _previous = stats;
      _previousAt = now;
      return TrafficSpeed.unknown;
    }
    final elapsedSeconds =
        now.difference(previousAt).inMicroseconds /
        Duration.microsecondsPerSecond;
    if (elapsedSeconds <= 0) {
      // Keep the older baseline; a zero/negative interval carries no
      // rate information and must not divide by zero.
      return TrafficSpeed.unknown;
    }
    if (stats.uploadTotal < previous.uploadTotal ||
        stats.downloadTotal < previous.downloadTotal) {
      // Cumulative totals only ever grow within one core run; a
      // decrease means the core restarted. Re-baseline and report
      // unknown for this interval instead of a negative speed.
      _previous = stats;
      _previousAt = now;
      return TrafficSpeed.unknown;
    }
    _previous = stats;
    _previousAt = now;
    return TrafficSpeed(
      uploadPerSecond:
          (stats.uploadTotal - previous.uploadTotal) / elapsedSeconds,
      downloadPerSecond:
          (stats.downloadTotal - previous.downloadTotal) / elapsedSeconds,
    );
  }
}

/// Local core runtime. The official core reports no start time, so
/// runtime is counted from when this process first sees the core in
/// a connected state. When the core was already running before the
/// app (re)started, that first observation is only an observation
/// start, not the core's real start — [isObservationStart] says so
/// and the UI/diagnostics must not claim otherwise.
class CoreRuntimeTracker {
  DateTime? _startedAt;
  bool _isObservationStart = false;

  DateTime? get startedAt => _startedAt;
  bool get isObservationStart => _isObservationStart;

  /// Record a state observation. [running] is connected or
  /// connectedUnverified. [startedByThisProcess] is true when this
  /// app process itself started/reloaded the core, making the
  /// recorded moment the real (validation-passed) start; otherwise
  /// it is merely when we first observed an already-running core.
  /// A disconnected observation clears the record.
  void observe({
    required bool running,
    required bool disconnected,
    required bool startedByThisProcess,
    required DateTime now,
  }) {
    if (disconnected) {
      _startedAt = null;
      _isObservationStart = false;
      return;
    }
    if (running && _startedAt == null) {
      _startedAt = now;
      _isObservationStart = !startedByThisProcess;
    }
  }

  void reset() {
    _startedAt = null;
    _isObservationStart = false;
  }

  /// Elapsed runtime at [now], or null when no running core has
  /// been observed (UI shows "—" or 0:00:00 when known stopped).
  Duration? elapsed(DateTime now) {
    final startedAt = _startedAt;
    if (startedAt == null) return null;
    final diff = now.difference(startedAt);
    return diff.isNegative ? Duration.zero : diff;
  }
}

/// h:mm:ss (hours unpadded, minutes/seconds two digits), matching
/// the home runtime card. Negative durations clamp to 0:00:00.
String formatRuntimeDuration(Duration duration) {
  final totalSeconds = duration.isNegative ? 0 : duration.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  return '$hours:$mm:$ss';
}
