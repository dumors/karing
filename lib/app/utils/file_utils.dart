import 'dart:convert';
import 'dart:io';

import 'package:open_dir/open_dir.dart';
import 'package:path/path.dart' as path;
import 'package:tuple/tuple.dart';

/// File helpers. All of them swallow filesystem errors: callers use them
/// for cleanup and best-effort reads where a missing file is normal.
class FileUtils {
  FileUtils._();

  /// Deletes a file, link or directory. A non-empty directory is only
  /// deleted when [recursive] is true. Missing paths are not an error.
  static Future<void> deletePath(
    String targetPath, {
    bool recursive = false,
  }) async {
    if (targetPath.isEmpty) {
      return;
    }
    try {
      final type = await FileSystemEntity.type(targetPath, followLinks: false);
      switch (type) {
        case FileSystemEntityType.file:
          await File(targetPath).delete();
          break;
        case FileSystemEntityType.directory:
          await Directory(targetPath).delete(recursive: recursive);
          break;
        case FileSystemEntityType.link:
          await Link(targetPath).delete();
          break;
        default:
          break;
      }
    } catch (_) {}
  }

  /// Reads a text file and deletes it afterwards (one-shot error reports
  /// dropped by the service process). Returns null when unreadable.
  static Future<String?> readAndDelete(String filePath) async {
    String? content;
    try {
      final file = File(filePath);
      if (await file.exists()) {
        content = await file.readAsString();
      }
    } catch (_) {
      content = null;
    }
    await deletePath(filePath);
    return content;
  }

  /// True when [filePath] exists and contains valid JSON.
  static Future<bool> validJsonFile(String filePath) async {
    try {
      final content = await File(filePath).readAsString();
      jsonDecode(content);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Opens [dirPath] in the system file manager (desktop).
  static Future<void> openDirectory(String dirPath) async {
    if (dirPath.isEmpty) {
      return;
    }
    try {
      final opened = await OpenDir().openNativeDir(path: dirPath);
      if (opened == true) {
        return;
      }
    } catch (_) {}
    try {
      if (Platform.isWindows) {
        await Process.start('explorer.exe', [dirPath]);
      } else if (Platform.isMacOS) {
        await Process.start('open', [dirPath]);
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', [dirPath]);
      }
    } catch (_) {}
  }

  static List<String> _recursionFile(
    String dirPath,
    Set<String>? extensionFilter,
  ) {
    final result = <String>[];
    final dir = Directory(dirPath);
    if (!dir.existsSync()) {
      return result;
    }
    final extensions = extensionFilter?.map((e) => e.toLowerCase()).toSet();
    try {
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is! File) {
          continue;
        }
        if (extensions != null &&
            !extensions.contains(path.extension(entity.path).toLowerCase())) {
          continue;
        }
        result.add(entity.path);
      }
    } catch (_) {}
    result.sort();
    return result;
  }

  /// All files under [dirPath] (recursively), optionally restricted to
  /// [extensionFilter] (extensions including the dot, e.g. `{'.zip'}`).
  static List<String> recursionFile(
    String dirPath, {
    Set<String>? extensionFilter,
  }) => _recursionFile(dirPath, extensionFilter);

  /// Same as [recursionFile] with the filter named `filter`.
  static List<String> recursiveFile(String dirPath, {Set<String>? filter}) =>
      _recursionFile(dirPath, filter);

  /// Reads at most the last [maxBytes] bytes of a text file (log tail).
  ///
  /// Returns the text plus whether the file was truncated. When
  /// [reverseLines] is true the lines come back newest-first, which is how
  /// the log viewer shows them. Returns null when the file is missing.
  static Future<Tuple2<String, bool>?> readAsStringReverse(
    String filePath,
    int maxBytes,
    bool reverseLines,
  ) async {
    try {
      final file = File(filePath);
      if (!await file.exists()) {
        return null;
      }
      final length = await file.length();
      final truncated = length > maxBytes;
      final start = truncated ? length - maxBytes : 0;
      final bytes = await file
          .openRead(start, length)
          .fold<List<int>>(<int>[], (all, chunk) => all..addAll(chunk));
      var text = utf8.decode(bytes, allowMalformed: true);
      if (truncated) {
        // The first line is almost certainly cut in half; drop it.
        final firstNewline = text.indexOf('\n');
        if (firstNewline >= 0) {
          text = text.substring(firstNewline + 1);
        }
      }
      if (reverseLines) {
        final lines = text.split('\n');
        // A trailing newline produces a final empty element; keep the
        // newest real line first instead of a blank line.
        if (lines.isNotEmpty && lines.last.isEmpty) {
          lines.removeLast();
        }
        text = lines.reversed.join('\n');
      }
      return Tuple2(text, truncated);
    } catch (_) {
      return null;
    }
  }
}

/// Debounced JSON file writer used by managers to persist state.
class FileSaver {
  String _savePath = '';
  Future<void> _pending = Future.value();
  void setSavePath(String path) => _savePath = path;
  String get savePath => _savePath;
  Future<void> saveAsJson(dynamic object) {
    final path = _savePath;
    if (path.isEmpty) return Future.value();
    _pending = _pending.then((_) async {
      try {
        final dynamic json =
            (object != null && object is! Map && object is! List)
            ? (object as dynamic).toJson()
            : object;
        final file = File(path);
        await file.parent.create(recursive: true);
        final tmp = File('$path.tmp');
        await tmp.writeAsString(jsonEncode(json), flush: true);
        await tmp.rename(path);
      } catch (_) {}
    });
    return _pending;
  }
}
