import 'dart:io';

import 'package:karing/app/utils/log.dart';

/// Recovery for a broken wintun driver (`wintun: Failed to setup
/// adapter`): uninstall the wintun driver package so the core can
/// install a fresh one on next start. Needs administrator rights;
/// failures are only logged (the caller shows its own dialog).
class WindowsTunFixUtils {
  WindowsTunFixUtils._();

  static Future<void> removeDriver() async {
    if (!Platform.isWindows) {
      return;
    }
    try {
      final ProcessResult list = await Process.run('pnputil', [
        '/enum-drivers',
      ]);
      final String output = list.stdout.toString();
      // Blocks look like:
      //   Published Name:     oem12.inf
      //   Original Name:      wintun.inf
      //   Provider Name:      WireGuard LLC
      final RegExp blockPattern = RegExp(
        r'Published Name:\s*(\S+\.inf)[\s\S]*?Original Name:\s*(\S+)',
        caseSensitive: false,
      );
      final List<String> publishedNames = [];
      for (final RegExpMatch match in blockPattern.allMatches(output)) {
        final String original = (match.group(2) ?? '').toLowerCase();
        if (original.contains('wintun')) {
          publishedNames.add(match.group(1)!);
        }
      }
      if (publishedNames.isEmpty) {
        Log.w('WindowsTunFixUtils: no wintun driver package found');
        return;
      }
      for (final String name in publishedNames) {
        final ProcessResult result = await Process.run('pnputil', [
          '/delete-driver',
          name,
          '/uninstall',
          '/force',
        ]);
        Log.i(
          'WindowsTunFixUtils delete-driver $name '
          'exit=${result.exitCode} ${result.stdout} ${result.stderr}',
        );
      }
    } catch (err) {
      Log.w('WindowsTunFixUtils.removeDriver exception: $err');
    }
  }
}
