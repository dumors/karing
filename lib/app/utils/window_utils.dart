import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:karing/app/utils/log.dart';
import 'package:nativeapi/nativeapi.dart' as nativeapi;

/// Desktop window show/hide and bounds persistence (nativeapi).
///
/// The app installs the bounds callbacks (backed by settings); this
/// class reads/writes the real window through them. Off desktop every
/// entry point is a safe no-op.
class WindowUtils {
  WindowUtils._();

  static ui.Rect Function()? getBounds;
  static Future<void> Function()? saveBounds;
  static void Function(double x, double y, double width, double height)?
  updateBounds;
  static double Function()? getMinWidth;
  static double Function()? getMinHeight;

  static bool get _isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  static nativeapi.Window? getWindow() {
    if (!_isDesktop) {
      return null;
    }
    try {
      return nativeapi.WindowManager.instance.getCurrent();
    } catch (err) {
      Log.w('WindowUtils.getWindow exception: $err');
      return null;
    }
  }

  static void showWindow() {
    try {
      final nativeapi.Window? window = getWindow();
      window?.show();
      window?.focus();
    } catch (err) {
      Log.w('WindowUtils.showWindow exception: $err');
    }
  }

  static void hideWindow() {
    try {
      getWindow()?.hide();
    } catch (err) {
      Log.w('WindowUtils.hideWindow exception: $err');
    }
  }

  /// Copy the window's current bounds into settings (not yet saved).
  static void updateWindowBounds() {
    try {
      final nativeapi.Window? window = getWindow();
      if (window == null || updateBounds == null) {
        return;
      }
      final nativeapi.Rectangle bounds = window.bounds;
      if (bounds.width <= 0 || bounds.height <= 0) {
        return;
      }
      updateBounds!(bounds.x, bounds.y, bounds.width, bounds.height);
    } catch (err) {
      Log.w('WindowUtils.updateWindowBounds exception: $err');
    }
  }

  static Future<void> saveWindowBounds() async {
    updateWindowBounds();
    try {
      await saveBounds?.call();
    } catch (err) {
      Log.w('WindowUtils.saveWindowBounds exception: $err');
    }
  }

  /// Restore saved bounds. Returns false when there is nothing usable
  /// saved, so the caller can center the window instead.
  static Future<bool> loadWindowBounds() async {
    try {
      final nativeapi.Window? window = getWindow();
      if (window == null || getBounds == null) {
        return false;
      }
      final ui.Rect rect = getBounds!();
      if (rect.width <= 0 || rect.height <= 0) {
        return false;
      }
      final double minWidth = getMinWidth?.call() ?? 0;
      final double minHeight = getMinHeight?.call() ?? 0;
      window.bounds = nativeapi.Rectangle(
        x: rect.left,
        y: rect.top,
        width: math.max(rect.width, minWidth),
        height: math.max(rect.height, minHeight),
      );
      return true;
    } catch (err) {
      Log.w('WindowUtils.loadWindowBounds exception: $err');
      return false;
    }
  }
}
