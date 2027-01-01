import 'dart:io';

/// Whether the system share sheet is usable on this platform. Sharing is
/// offered on mobile and macOS/Windows; on Linux share_plus has no native
/// implementation, so the share entries are hidden there.
class ShareUtils {
  ShareUtils._();

  static bool support() =>
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.isMacOS ||
      Platform.isWindows;
}
