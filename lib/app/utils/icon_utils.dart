import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:karing/app/utils/log.dart';

/// Process icon extraction (Windows only, used by the connections
/// screen). Degraded implementation: asks PowerShell / System.Drawing
/// for the executable's associated icon and caches the PNG.
class IconUtils {
  IconUtils._();

  static final Map<String, Image?> _cache = {};

  static Future<Image?> getProcessIcon(String processPath) async {
    if (!Platform.isWindows || processPath.isEmpty) {
      return null;
    }
    if (_cache.containsKey(processPath)) {
      return _cache[processPath];
    }
    Image? image;
    try {
      final File exe = File(processPath);
      if (await exe.exists()) {
        final Directory temp = await Directory.systemTemp.createTemp(
          'karing_icon',
        );
        final String pngPath = '${temp.path}\\icon.png';
        final String escapedExe = processPath.replaceAll("'", "''");
        final String escapedPng = pngPath.replaceAll("'", "''");
        final String script =
            'Add-Type -AssemblyName System.Drawing; '
            "\$icon = [System.Drawing.Icon]::ExtractAssociatedIcon('$escapedExe'); "
            'if (\$icon -ne \$null) { '
            "\$bitmap = \$icon.ToBitmap(); "
            "\$bitmap.Save('$escapedPng', [System.Drawing.Imaging.ImageFormat]::Png); "
            '}';
        final ProcessResult result = await Process.run('powershell', [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          script,
        ]).timeout(const Duration(seconds: 10));
        final File png = File(pngPath);
        if (result.exitCode == 0 && await png.exists()) {
          final Uint8List bytes = await png.readAsBytes();
          if (bytes.isNotEmpty) {
            image = Image.memory(bytes);
          }
        }
        try {
          await temp.delete(recursive: true);
        } catch (_) {}
      }
    } catch (err) {
      Log.w('IconUtils.getProcessIcon $processPath exception: $err');
    }
    _cache[processPath] = image;
    return image;
  }
}
