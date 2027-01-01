import 'package:karing/app/utils/log.dart';

/// Detects "no space left on device" failures anywhere in the app and
/// notifies the home screen once in a while so it can warn the user,
/// instead of every caller showing its own dialog.
class ErrorReporterUtils {
  ErrorReporterUtils._();

  static void Function()? _onNoSpace;
  static DateTime? _lastReported;

  static void register(void Function()? callback) {
    _onNoSpace = callback;
  }

  /// Returns true when [err] looks like a disk-full error.
  static bool tryReportNoSpace(String err) {
    final String lower = err.toLowerCase();
    final bool noSpace =
        lower.contains('no space left') ||
        lower.contains('enospc') ||
        lower.contains('errno = 28') ||
        lower.contains('errno=28') ||
        lower.contains('disk full') ||
        lower.contains('not enough space') ||
        lower.contains('0x80070070'); // Windows ERROR_DISK_FULL
    if (!noSpace) {
      return false;
    }
    Log.e('ErrorReporterUtils no space: $err');
    final DateTime now = DateTime.now();
    if (_lastReported == null ||
        now.difference(_lastReported!) > const Duration(minutes: 1)) {
      _lastReported = now;
      _onNoSpace?.call();
    }
    return true;
  }
}
