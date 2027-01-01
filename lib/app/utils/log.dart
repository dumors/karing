import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:karing/app/utils/path_utils.dart';

/// App log: every line goes to the console and, once [init] has run, to
/// the log file in the profile directory (shown in the file viewer).
/// Lines logged before [init] are buffered and flushed into the file, so
/// early startup failures are not lost.
class Log {
  Log._();

  static const int _kMaxFileBytes = 5 * 1024 * 1024;
  static const int _kMaxBufferedLines = 1000;

  static IOSink? _sink;
  static final List<String> _buffer = [];

  static Future<void> init() async {
    if (_sink != null) {
      return;
    }
    try {
      final filePath = await PathUtils.logFilePath();
      final file = File(filePath);
      // Rotate once at startup instead of growing without bound.
      if (await file.exists() && await file.length() > _kMaxFileBytes) {
        final rotated = File('$filePath.1');
        if (await rotated.exists()) {
          await rotated.delete();
        }
        await file.rename(rotated.path);
      }
      _sink = file.openWrite(mode: FileMode.append);
      for (final line in _buffer) {
        _sink!.writeln(line);
      }
      _buffer.clear();
      await _sink!.flush();
    } catch (_) {
      // Logging must never take the app down; console output still works.
      _sink = null;
    }
  }

  static Future<void> uninit() async {
    final sink = _sink;
    _sink = null;
    if (sink != null) {
      try {
        await sink.flush();
        await sink.close();
      } catch (_) {}
    }
  }

  static void _write(String level, Object? message) {
    final now = DateTime.now();
    final line = '${now.toIso8601String()} [$level] ${message ?? ''}';
    debugPrint(line);
    final sink = _sink;
    if (sink != null) {
      try {
        sink.writeln(line);
      } catch (_) {}
    } else if (_buffer.length < _kMaxBufferedLines) {
      _buffer.add(line);
    }
  }

  static void d(Object? message) => _write('D', message);
  static void i(Object? message) => _write('I', message);
  static void w(Object? message) => _write('W', message);
  static void e(Object? message) => _write('E', message);
}
