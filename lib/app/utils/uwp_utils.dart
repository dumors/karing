// ignore_for_file: non_constant_identifier_names

import 'dart:io';

import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/log.dart';

/// One UWP app container (name + SID) that can be exempted from
/// loopback isolation so it can reach the local proxy.
class UWPMapping {
  String name;
  String sid;

  UWPMapping({this.name = '', this.sid = ''});
}

/// Windows UWP loopback exemption via `CheckNetIsolation.exe`.
/// Safe no-ops off Windows. Method name casing follows the original
/// API.
class UWPUtils {
  UWPUtils._();

  static const String _kMappingsKey =
      'HKCU\\Software\\Classes\\Local Settings\\Software\\Microsoft\\'
      'Windows\\CurrentVersion\\AppContainer\\Mappings';

  static final RegExp _sidPattern = RegExp(r'S-1-15-2-[\d-]+');

  /// All app containers registered for the current user.
  static Future<List<UWPMapping>> getMappings() async {
    if (!Platform.isWindows) {
      return [];
    }
    try {
      final ProcessResult result = await Process.run('reg', [
        'query',
        _kMappingsKey,
        '/s',
      ]);
      final Map<String, UWPMapping> bySid = {};
      String? currentSid;
      for (final String line in result.stdout.toString().split('\n')) {
        final String trimmed = line.trim();
        final RegExpMatch? sidMatch = _sidPattern.firstMatch(trimmed);
        if (trimmed.contains('AppContainer\\Mappings\\') && sidMatch != null) {
          currentSid = sidMatch.group(0);
          bySid.putIfAbsent(currentSid!, () => UWPMapping(sid: currentSid!));
          continue;
        }
        if (currentSid == null) {
          continue;
        }
        // Value lines: "    DisplayName    REG_SZ    Some App"
        final RegExpMatch? valueMatch = RegExp(
          r'^(DisplayName|Moniker)\s+REG_SZ\s+(.*)$',
        ).firstMatch(trimmed);
        if (valueMatch != null) {
          final UWPMapping mapping = bySid[currentSid]!;
          final String value = valueMatch.group(2)!.trim();
          if (valueMatch.group(1) == 'DisplayName' || mapping.name.isEmpty) {
            mapping.name = value;
          }
        }
      }
      final List<UWPMapping> mappings = bySid.values
          .where((UWPMapping e) => e.sid.isNotEmpty)
          .toList();
      for (final UWPMapping mapping in mappings) {
        if (mapping.name.isEmpty) {
          mapping.name = mapping.sid;
        }
      }
      return mappings;
    } catch (err) {
      Log.w('UWPUtils.getMappings exception: $err');
      return [];
    }
  }

  /// SIDs currently exempted from loopback isolation.
  static Future<ReturnResult<Set<String>>> getNetIsolation() async {
    if (!Platform.isWindows) {
      return ReturnResult<Set<String>>(data: {});
    }
    try {
      final ProcessResult result = await Process.run('CheckNetIsolation', [
        'LoopbackExempt',
        '-s',
      ]);
      if (result.exitCode != 0) {
        return ReturnResult<Set<String>>(
          error: ReturnResultError(
            'CheckNetIsolation failed: ${result.stderr}',
            report: false,
          ),
        );
      }
      final Set<String> sids = _sidPattern
          .allMatches(result.stdout.toString())
          .map((RegExpMatch e) => e.group(0)!)
          .toSet();
      return ReturnResult<Set<String>>(data: sids);
    } catch (err, stacktrace) {
      return ReturnResult<Set<String>>(
        error: ReturnResultError(
          err.toString(),
          report: false,
          stacktrace: stacktrace,
        ),
      );
    }
  }

  /// Add ([add] true) or remove loopback exemptions for [sids].
  static Future<void> SetNetIsolation(Set<String> sids, bool add) async {
    if (!Platform.isWindows) {
      return;
    }
    for (final String sid in sids) {
      try {
        final ProcessResult result = await Process.run('CheckNetIsolation', [
          'LoopbackExempt',
          add ? '-a' : '-d',
          '-p=$sid',
        ]);
        if (result.exitCode != 0) {
          Log.w(
            'UWPUtils.SetNetIsolation $sid add=$add '
            'exit=${result.exitCode} ${result.stderr}',
          );
        }
      } catch (err) {
        Log.w('UWPUtils.SetNetIsolation $sid exception: $err');
      }
    }
  }

  static Future<void> ClearNetIsolation() async {
    if (!Platform.isWindows) {
      return;
    }
    try {
      await Process.run('CheckNetIsolation', ['LoopbackExempt', '-c']);
    } catch (err) {
      Log.w('UWPUtils.ClearNetIsolation exception: $err');
    }
  }
}
