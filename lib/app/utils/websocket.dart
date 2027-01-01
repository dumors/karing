import 'dart:async';
import 'dart:io';

import 'package:karing/app/utils/log.dart';

/// Minimal text websocket client (core log / traffic streams), with
/// optional HTTP-proxy routing through the local mixed inbound.
class Websocket {
  final String url;
  final String? userAgent;

  /// Proxy in `PROXY host:port` form, as produced for the local mixed
  /// inbound; null means direct.
  final String? proxy;
  final void Function(String message) onMessage;
  final void Function()? onDone;
  final void Function(dynamic error)? onError;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  bool _closing = false;

  Websocket({
    required this.url,
    this.userAgent,
    this.proxy,
    required this.onMessage,
    this.onDone,
    this.onError,
  });

  bool connected() {
    return _socket != null && _socket!.readyState == WebSocket.open;
  }

  Future<void> connect() async {
    if (connected()) {
      return;
    }
    _closing = false;
    final HttpClient client = HttpClient();
    if (proxy != null && proxy!.isNotEmpty) {
      final String proxyValue = proxy!;
      client.findProxy = (Uri uri) => proxyValue;
    } else {
      client.findProxy = (Uri uri) => 'DIRECT';
    }
    try {
      final Map<String, dynamic> headers = {};
      if (userAgent != null && userAgent!.isNotEmpty) {
        headers[HttpHeaders.userAgentHeader] = userAgent;
      }
      _socket = await WebSocket.connect(
        url,
        headers: headers,
        customClient: client,
      ).timeout(const Duration(seconds: 15));
    } catch (err) {
      client.close(force: true);
      Log.w('Websocket connect $url exception: $err');
      onError?.call(err);
      return;
    }
    _subscription = _socket!.listen(
      (dynamic data) {
        if (data is String) {
          onMessage(data);
        } else if (data is List<int>) {
          onMessage(String.fromCharCodes(data));
        }
      },
      onError: (dynamic err) {
        Log.w('Websocket $url error: $err');
        onError?.call(err);
      },
      onDone: () {
        final bool wasClosing = _closing;
        _socket = null;
        _subscription = null;
        if (!wasClosing) {
          // Callers typically call disconnect() from here; that is a
          // no-op now that the socket is already gone.
          onDone?.call();
        }
      },
      cancelOnError: false,
    );
  }

  Future<void> disconnect() async {
    _closing = true;
    final StreamSubscription<dynamic>? subscription = _subscription;
    final WebSocket? socket = _socket;
    _subscription = null;
    _socket = null;
    try {
      await subscription?.cancel();
    } catch (_) {}
    try {
      await socket?.close();
    } catch (_) {}
  }
}
