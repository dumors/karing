import 'package:flutter/widgets.dart';
import 'package:karing/app/utils/log.dart';

/// Crash reporting hooks.
///
/// Sentry is deliberately disabled in this build (cut by decision):
/// exceptions are written to the local log only and nothing is sent to
/// any server. Signatures stay so callers compile unchanged.
class SentryUtils {
  SentryUtils._();

  static void captureException(
    String tag,
    List<String> args,
    Object exception,
    StackTrace stackTrace,
  ) {
    Log.e('[$tag] ${args.join(' ')} $exception\n$stackTrace');
  }

  static void feedback(String text) {
    Log.i('feedback: $text');
  }

  /// Navigation observer (spelling follows the original API). No-op:
  /// no breadcrumbs leave the device.
  static NavigatorObserver getOvserver() {
    return _NoopNavigatorObserver();
  }
}

class _NoopNavigatorObserver extends NavigatorObserver {}
