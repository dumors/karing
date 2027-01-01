import 'dart:io';

import 'package:archive/archive.dart';
import 'package:karing/app/runtime/return_result.dart';
import 'package:path/path.dart' as path;

/// Zip pack/unpack for profile backup & restore. Entries are stored by
/// base name only (the profile directory is flat), and extraction refuses
/// entries that would escape the target directory.
class ZipUtils {
  ZipUtils._();

  /// Packs [filePaths] into [zipPath] under their base names.
  /// Returns an error instead of throwing.
  static Future<ReturnResultError?> zip(
    List<String> filePaths,
    String zipPath,
  ) async {
    try {
      final archive = Archive();
      for (final filePath in filePaths) {
        final file = File(filePath);
        if (!await file.exists()) {
          return ReturnResultError('file not exist: $filePath');
        }
        final bytes = await file.readAsBytes();
        archive.addFile(
          ArchiveFile(path.basename(filePath), bytes.length, bytes),
        );
      }
      final encoded = ZipEncoder().encodeBytes(archive);
      final out = File(zipPath);
      await out.parent.create(recursive: true);
      await out.writeAsBytes(encoded, flush: true);
      return null;
    } catch (err) {
      return ReturnResultError(err.toString());
    }
  }

  /// Lists the entry names inside [zipPath].
  static Future<ReturnResult<List<String>>> list(String zipPath) async {
    try {
      final bytes = await File(zipPath).readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);
      return ReturnResult(
        data: archive.files.map((file) => file.name).toList(),
      );
    } catch (err) {
      return ReturnResult(error: ReturnResultError(err.toString()));
    }
  }

  /// Extracts [zipPath] into [dirPath]. When [whiteList] is non-empty,
  /// only entries whose base name is in it are written. Entries with
  /// absolute or parent-escaping paths are skipped.
  static Future<ReturnResultError?> unzip(
    String zipPath,
    String dirPath, {
    Set<String> whiteList = const {},
  }) async {
    try {
      final bytes = await File(zipPath).readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);
      final targetDir = Directory(dirPath);
      await targetDir.create(recursive: true);
      final normalizedTarget = path.normalize(targetDir.absolute.path);
      for (final entry in archive.files) {
        if (!entry.isFile) {
          continue;
        }
        final baseName = path.basename(entry.name);
        if (whiteList.isNotEmpty && !whiteList.contains(baseName)) {
          continue;
        }
        // Keep the entry's relative structure but never leave dirPath.
        final destination = path.normalize(
          path.join(normalizedTarget, entry.name),
        );
        if (!path.isWithin(normalizedTarget, destination)) {
          continue;
        }
        final outFile = File(destination);
        await outFile.parent.create(recursive: true);
        await outFile.writeAsBytes(entry.content as List<int>, flush: true);
      }
      return null;
    } catch (err) {
      return ReturnResultError(err.toString());
    }
  }
}
