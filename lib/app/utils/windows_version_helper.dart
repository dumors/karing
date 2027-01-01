import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Windows OS version, read through RtlGetVersion (which, unlike
/// GetVersionEx, is not subject to compatibility shims). On non-Windows
/// platforms, or when the version cannot be determined, all fields are 0;
/// callers treat majorVersion == 0 as "unknown" and let the app start.
class VersionHelper {
  VersionHelper._(this.majorVersion, this.minorVersion, this.buildNumber);

  static final VersionHelper instance = _detect();

  final int majorVersion;
  final int minorVersion;
  final int buildNumber;

  static VersionHelper _detect() {
    if (!Platform.isWindows) {
      return VersionHelper._(0, 0, 0);
    }
    try {
      final ntdll = DynamicLibrary.open('ntdll.dll');
      final rtlGetVersion = ntdll
          .lookupFunction<
            Int32 Function(Pointer<Uint8>),
            int Function(Pointer<Uint8>)
          >('RtlGetVersion');
      // OSVERSIONINFOEXW is 284 bytes: size, major, minor, build,
      // platformId, szCSDVersion[128] UTF-16, service pack, suite, type.
      const structSize = 284;
      final buffer = calloc<Uint8>(structSize);
      try {
        buffer.cast<Uint32>().value = structSize;
        final status = rtlGetVersion(buffer);
        if (status != 0) {
          return _fromOperatingSystemVersion();
        }
        final fields = buffer.cast<Uint32>();
        return VersionHelper._(fields[1], fields[2], fields[3]);
      } finally {
        calloc.free(buffer);
      }
    } catch (_) {
      return _fromOperatingSystemVersion();
    }
  }

  /// Fallback: parse `Platform.operatingSystemVersion`, e.g.
  /// `"Windows 10 Pro" 10.0 (Build 19045)`.
  static VersionHelper _fromOperatingSystemVersion() {
    final match = RegExp(
      r'(\d+)\.(\d+)(?:\D+Build\s+(\d+))?',
    ).firstMatch(Platform.operatingSystemVersion);
    if (match == null) {
      return VersionHelper._(0, 0, 0);
    }
    return VersionHelper._(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.tryParse(match.group(3) ?? '') ?? 0,
    );
  }
}
