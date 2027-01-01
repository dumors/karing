import 'dart:async';

/// Tracks whether the app is in the foreground and notifies registered
/// listeners on resume/pause transitions.
///
/// The UI layer feeds state changes in ([stateResumed], [statePaused],
/// [stateInactive], [stateLaunch]) from Flutter lifecycle and desktop
/// window events; the rest of the app only reads [isPaused] and registers
/// callbacks. (Class name spelling is as in the original code.)
class AppLifecycleStateNofity {
  AppLifecycleStateNofity._();

  static bool _inited = false;
  static bool _paused = false;
  static bool _resumed = false;
  static String _lastReason = '';

  // Keyed by caller-supplied id (usually hashCode) so a screen can replace
  // or remove its callback. A null key registers an anonymous callback
  // that cannot be removed; several of those may coexist.
  static final Map<Object, FutureOr<void> Function()> _onResumed = {};
  static final Map<Object, FutureOr<void> Function()> _onPaused = {};

  static void init() {
    _inited = true;
  }

  static void uninit() {
    _inited = false;
    _onResumed.clear();
    _onPaused.clear();
  }

  static bool isPaused() => _paused;

  static String lastReason() => _lastReason;

  /// Registers (or, with a null [callback], removes) a resume listener.
  static void onStateResumed(Object? key, FutureOr<void> Function()? callback) {
    _register(_onResumed, key, callback);
  }

  /// Registers (or, with a null [callback], removes) a pause listener.
  static void onStatePaused(Object? key, FutureOr<void> Function()? callback) {
    _register(_onPaused, key, callback);
  }

  static void _register(
    Map<Object, FutureOr<void> Function()> map,
    Object? key,
    FutureOr<void> Function()? callback,
  ) {
    if (callback == null) {
      if (key != null) {
        map.remove(key);
      }
      return;
    }
    map[key ?? Object()] = callback;
  }

  static void _fire(Map<Object, FutureOr<void> Function()> map) {
    // Copy first: callbacks may register/unregister while running.
    for (final callback in List.of(map.values)) {
      try {
        final result = callback();
        if (result is Future) {
          result.catchError((_) {});
        }
      } catch (_) {}
    }
  }

  /// Called once at startup. When the app was launched at system startup
  /// it starts hidden, i.e. paused, until the user brings it forward.
  static void stateLaunch(bool launchAtStartup) {
    _lastReason = 'launch';
    _paused = launchAtStartup;
    _resumed = !launchAtStartup;
  }

  static void stateResumed(String reason) {
    _lastReason = reason;
    final wasResumed = _resumed && !_paused;
    _paused = false;
    _resumed = true;
    if (_inited && !wasResumed) {
      _fire(_onResumed);
    }
  }

  static void statePaused(String reason) {
    _lastReason = reason;
    final wasPaused = _paused;
    _paused = true;
    _resumed = false;
    if (_inited && !wasPaused) {
      _fire(_onPaused);
    }
  }

  /// Transient states (app switcher, hidden window): not treated as
  /// paused, so timers keep running and no pause callbacks fire; the
  /// following resume still notifies listeners so they can redraw.
  static void stateInactive(String reason) {
    _lastReason = reason;
    _resumed = false;
  }

  /// Re-syncs with the current state after the first frame: if the app is
  /// in the foreground, resume listeners get their initial call.
  static Future<void> updateState() async {
    if (!_paused) {
      final wasResumed = _resumed;
      _resumed = true;
      if (_inited && !wasResumed) {
        _fire(_onResumed);
      }
    }
  }
}
