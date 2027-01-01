// ignore_for_file: constant_identifier_names

import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Windows session-change notifications.
///
/// The app only needs one thing from the Win32 message loop: quit when the
/// console session is disconnected (user switching / logoff), so the VPN
/// service is not left running under another user. Subclassing the Flutter
/// window from Dart is not safe (window messages are dispatched on the
/// platform thread, not the Dart isolate thread), so on Windows this
/// polls the current session's connect state through
/// WTSQuerySessionInformation and synthesizes the same
/// WM_WTSSESSION_CHANGE / WTS_CONSOLE_DISCONNECT events. On other
/// platforms registration is a no-op.
class WindowMessageUtils {
  WindowMessageUtils._();

  // Win32 constants (winuser.h / wtsapi32.h).
  static const int WM_WTSSESSION_CHANGE = 0x02B1;
  static const int WTS_CONSOLE_CONNECT = 0x1;
  static const int WTS_CONSOLE_DISCONNECT = 0x2;
  static const int WTS_REMOTE_CONNECT = 0x3;
  static const int WTS_REMOTE_DISCONNECT = 0x4;
  static const int WTS_SESSION_LOGON = 0x5;
  static const int WTS_SESSION_LOGOFF = 0x6;
  static const int WTS_SESSION_LOCK = 0x7;
  static const int WTS_SESSION_UNLOCK = 0x8;

  static const int _wtsCurrentSession = 0xFFFFFFFF;
  static const int _wtsConnectState = 8; // WTS_INFO_CLASS.WTSConnectState
  static const int _wtsActive = 0; // WTS_CONNECTSTATE_CLASS.WTSActive

  static final Map<int, FutureOr<void> Function(int, int, int)> _callbacks = {};
  static Timer? _pollTimer;
  static int? _lastConnectState;

  /// Registers [callback] for a window [message] (or, as the existing call
  /// sites do, for a WTS event code such as [WTS_CONSOLE_DISCONNECT]).
  /// The callback receives `(message, wparam, lparam)`.
  static void setMessageEventCallback(
    int message,
    FutureOr<void> Function(int message, int wparam, int lparam) callback,
  ) {
    _callbacks[message] = callback;
    _startPolling();
  }

  static void cancelMessageEventCallback(int message) {
    _callbacks.remove(message);
    if (_callbacks.isEmpty) {
      _stopPolling();
    }
  }

  static void cancelAllMessageEventCallback() {
    _callbacks.clear();
    _stopPolling();
  }

  /// Dispatches a (real or synthesized) message to the registered
  /// callback, if any. A WM_WTSSESSION_CHANGE also reaches a callback
  /// registered directly for its wparam event code.
  static void handleMessage(int message, int wparam, int lparam) {
    final callback = _callbacks[message];
    if (callback != null) {
      _invoke(callback, message, wparam, lparam);
    }
    if (message == WM_WTSSESSION_CHANGE) {
      final eventCallback = _callbacks[wparam];
      if (eventCallback != null && !identical(eventCallback, callback)) {
        _invoke(eventCallback, message, wparam, lparam);
      }
    }
  }

  static void _invoke(
    FutureOr<void> Function(int, int, int) callback,
    int message,
    int wparam,
    int lparam,
  ) {
    try {
      final result = callback(message, wparam, lparam);
      if (result is Future) {
        result.catchError((_) {});
      }
    } catch (_) {}
  }

  static void _startPolling() {
    if (!Platform.isWindows || _pollTimer != null) {
      return;
    }
    _lastConnectState = _queryConnectState();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      final state = _queryConnectState();
      if (state == null) {
        return;
      }
      final previous = _lastConnectState;
      _lastConnectState = state;
      if (previous == null || previous == state) {
        return;
      }
      if (previous == _wtsActive && state != _wtsActive) {
        handleMessage(WM_WTSSESSION_CHANGE, WTS_CONSOLE_DISCONNECT, 0);
      } else if (previous != _wtsActive && state == _wtsActive) {
        handleMessage(WM_WTSSESSION_CHANGE, WTS_CONSOLE_CONNECT, 0);
      }
    });
  }

  static void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _lastConnectState = null;
  }

  static int? _queryConnectState() {
    try {
      final wtsapi = DynamicLibrary.open('wtsapi32.dll');
      final query = wtsapi
          .lookupFunction<
            Int32 Function(
              IntPtr,
              Uint32,
              Int32,
              Pointer<Pointer<Uint8>>,
              Pointer<Uint32>,
            ),
            int Function(
              int,
              int,
              int,
              Pointer<Pointer<Uint8>>,
              Pointer<Uint32>,
            )
          >('WTSQuerySessionInformationW');
      final freeMemory = wtsapi
          .lookupFunction<
            Void Function(Pointer<Uint8>),
            void Function(Pointer<Uint8>)
          >('WTSFreeMemory');
      final buffer = calloc<Pointer<Uint8>>();
      final bytes = calloc<Uint32>();
      try {
        final ok = query(
          0, // WTS_CURRENT_SERVER_HANDLE
          _wtsCurrentSession,
          _wtsConnectState,
          buffer,
          bytes,
        );
        if (ok == 0 || buffer.value == nullptr) {
          return null;
        }
        final state = buffer.value.cast<Int32>().value;
        freeMemory(buffer.value);
        return state;
      } finally {
        calloc.free(buffer);
        calloc.free(bytes);
      }
    } catch (_) {
      return null;
    }
  }
}
