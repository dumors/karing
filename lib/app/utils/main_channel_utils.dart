import 'dart:io';

import 'package:flutter/services.dart';
import 'package:karing/app/utils/log.dart';

/// Android main method channel (`channel_main_method`, registered by
/// MainActivity). Currently used to fetch a pending connect /
/// disconnect / reconnect command delivered by broadcast.
class MainChannel {
  MainChannel._();

  static const MethodChannel _channel = MethodChannel('channel_main_method');

  static void init() {
    if (!Platform.isAndroid) {
      return;
    }
    _channel.setMethodCallHandler((MethodCall call) async {
      // No native-to-Dart methods are handled today; answering null
      // keeps unknown calls from crashing the native side.
      Log.d('MainChannel call from native: ${call.method}');
      return null;
    });
  }

  static void uninit() {
    if (!Platform.isAndroid) {
      return;
    }
    _channel.setMethodCallHandler(null);
  }

  static Future<T?> call<T>(String method, Map<String, dynamic> args) async {
    if (!Platform.isAndroid) {
      return null;
    }
    try {
      return await _channel.invokeMethod<T>(method, args);
    } catch (err) {
      Log.w('MainChannel.call $method exception: $err');
      return null;
    }
  }
}
