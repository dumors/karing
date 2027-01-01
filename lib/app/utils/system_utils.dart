import 'dart:io';

import 'package:karing/app/utils/log.dart';

/// Misc operating-system information for diagnostics screens.
class SystemUtils {
  SystemUtils._();

  /// Human-readable routing table (net check screen).
  static Future<String> getRouteTable() async {
    try {
      if (Platform.isWindows) {
        final ProcessResult result = await Process.run('route', ['print']);
        return result.stdout.toString();
      }
      if (Platform.isMacOS) {
        final ProcessResult result = await Process.run('netstat', ['-rn']);
        return result.stdout.toString();
      }
      if (Platform.isLinux) {
        ProcessResult result = await Process.run('ip', ['route', 'show']);
        if (result.exitCode != 0) {
          result = await Process.run('netstat', ['-rn']);
        }
        return result.stdout.toString();
      }
      if (Platform.isAndroid) {
        // No shell tools guaranteed; /proc is always readable.
        final StringBuffer buffer = StringBuffer();
        final File route = File('/proc/net/route');
        if (await route.exists()) {
          buffer.writeln(await route.readAsString());
        }
        final File route6 = File('/proc/net/ipv6_route');
        if (await route6.exists()) {
          buffer.writeln(await route6.readAsString());
        }
        final String text = buffer.toString().trim();
        return text.isEmpty ? 'route table unavailable' : text;
      }
      return 'route table unavailable on ${Platform.operatingSystem}';
    } catch (err) {
      Log.w('SystemUtils.getRouteTable exception: $err');
      return 'get route table failed: $err';
    }
  }
}
