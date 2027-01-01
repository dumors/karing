import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';

/// Screen-reader announcements for state changes (connected, disconnected,
/// dialogs, switches). The enabled flag defaults to whether the system
/// reports accessible navigation; the settings switch overrides it.
class AccessibilityUtils {
  AccessibilityUtils._();

  static bool? _enabledOverride;

  static bool getAccessibilityEnabled() {
    if (_enabledOverride != null) {
      return _enabledOverride!;
    }
    try {
      return SemanticsBinding
          .instance
          .accessibilityFeatures
          .accessibleNavigation;
    } catch (_) {
      return false;
    }
  }

  static void setAccessibilityEnabled(bool enabled) {
    _enabledOverride = enabled;
  }

  /// Announces [message] to assistive technology. No-op when accessibility
  /// announcements are disabled or the message is empty.
  static void announce(BuildContext context, String message) {
    if (message.isEmpty || !getAccessibilityEnabled()) {
      return;
    }
    try {
      final view = View.of(context);
      final direction = Directionality.maybeOf(context) ?? TextDirection.ltr;
      SemanticsService.sendAnnouncement(view, message, direction);
    } catch (_) {}
  }
}
