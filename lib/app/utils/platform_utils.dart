import 'dart:io';

/// Platform name constants matching [Platform.operatingSystem] values, plus
/// the two coarse groupings the UI branches on.
class PlatformUtils {
  PlatformUtils._();

  static const String android = 'android';
  static const String ios = 'ios';
  static const String macos = 'macos';
  static const String windows = 'windows';
  static const String linux = 'linux';
  static const String fuchsia = 'fuchsia';

  static bool isPC() =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  static bool isMobile() => Platform.isAndroid || Platform.isIOS;
}
