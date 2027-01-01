import 'dart:io';

import 'package:flutter_install_referrer/flutter_install_referrer.dart';
import 'package:karing/app/utils/log.dart';

/// Install channel detection: which store / package format this build
/// came from. Used to pick update channels and installer extensions.
///
/// NOTE (reconstructed file): the original channel naming could not be
/// recovered. Mobile returns the `flutter_install_referrer` enum name;
/// desktop returns a build-time `channel` define when present, else a
/// Linux package-format guess (appimage / deb / rpm). Callers only
/// substring-match these values.
class InstallReferrerUtils {
  InstallReferrerUtils._();

  static String? _cached;

  static String getBuildChannelName() {
    const String defined = String.fromEnvironment('channel');
    if (defined.isNotEmpty) {
      return defined;
    }
    if (Platform.isLinux) {
      final String? appImage = Platform.environment['APPIMAGE'];
      if ((appImage != null && appImage.isNotEmpty) ||
          Platform.resolvedExecutable.toLowerCase().contains('.appimage')) {
        return 'appimage';
      }
      // Heuristic only: system package installs live under /usr.
      final String exe = Platform.resolvedExecutable;
      if (exe.startsWith('/usr/')) {
        if (File('/etc/debian_version').existsSync()) {
          return 'deb';
        }
        if (File('/etc/redhat-release').existsSync() ||
            File('/etc/fedora-release').existsSync()) {
          return 'rpm';
        }
      }
      return 'linux';
    }
    return Platform.operatingSystem;
  }

  static Future<String> getString() async {
    if (_cached != null) {
      return _cached!;
    }
    String result = getBuildChannelName();
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final InstallationAppReferrer referrer = await InstallReferrer.referrer;
        result = referrer.name;
      } catch (err) {
        Log.w('InstallReferrerUtils.getString exception: $err');
      }
    }
    _cached = result;
    return result;
  }
}
