import 'dart:async';
import 'dart:io';

import 'package:move_to_background/move_to_background.dart';

/// Sends the app to the background (Android/iOS) instead of closing it,
/// e.g. after a quick-action connect or a back press on the home screen.
class MoveToBackgroundUtils {
  MoveToBackgroundUtils._();

  /// Moves the app to the background, optionally after [duration] so the
  /// user can see the result of the action first. No-op on desktop.
  static void moveToBackground({Duration? duration}) {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return;
    }
    Future<void> move() async {
      try {
        await MoveToBackground.moveTaskToBack();
      } catch (_) {}
    }

    if (duration == null || duration == Duration.zero) {
      move();
    } else {
      Future.delayed(duration, move);
    }
  }
}
