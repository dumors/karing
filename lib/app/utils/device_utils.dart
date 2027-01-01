import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';

/// Device capability checks.
class DeviceUtils {
  DeviceUtils._();

  static bool? _disableOrientation;

  /// True when orientation settings make no sense on this device: a TV
  /// (leanback / television feature) is fixed landscape, and desktop
  /// windows have no orientation at all. The UI hides the auto-orientation
  /// option and skips preferred-orientation setup in that case.
  static Future<bool> disableOrientation() async {
    if (_disableOrientation != null) {
      return _disableOrientation!;
    }
    var result = false;
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      result = true;
    } else if (Platform.isAndroid) {
      try {
        final info = await DeviceInfoPlugin().androidInfo;
        result =
            info.systemFeatures.contains('android.hardware.type.television') ||
            info.systemFeatures.contains('android.software.leanback');
      } catch (_) {
        result = false;
      }
    }
    _disableOrientation = result;
    return result;
  }
}
