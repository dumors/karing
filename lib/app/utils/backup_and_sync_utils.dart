import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/path_utils.dart';

/// One file that may go into a backup zip.
class BackupZipFileItem {
  String fileName;
  bool required;

  BackupZipFileItem({required this.fileName, required this.required});
}

/// Backup zip naming / contents / validation.
///
/// NOTE (reconstructed file): the exact original zip file name pattern
/// and item class name could not be recovered; the name is only used
/// for display and file picking, and the item type only inside this
/// app, so both are self-consistent.
class BackupAndSyncUtils {
  BackupAndSyncUtils._();

  static const String zipExtension = 'zip';

  static String getZipFileName() {
    final DateTime now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return 'karing_backup_${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}.$zipExtension';
  }

  /// Files packed into a backup. Required files abort the backup when
  /// missing; optional ones are packed when present.
  static List<BackupZipFileItem> getZipFileNameList() {
    return [
      BackupZipFileItem(
        fileName: PathUtils.subscribeFileName(),
        required: true,
      ),
      BackupZipFileItem(
        fileName: PathUtils.diversionGroupFileName(),
        required: true,
      ),
      BackupZipFileItem(
        fileName: PathUtils.subscribeUseFileName(),
        required: true,
      ),
      BackupZipFileItem(fileName: PathUtils.settingFileName(), required: true),
      BackupZipFileItem(
        fileName: PathUtils.remoteISPConfigFileName(),
        required: false,
      ),
    ];
  }

  /// Check that [zipPath] is a readable zip containing at least one
  /// known backup file and no path-traversal entries. Returns null when
  /// the backup looks usable; the restore path itself whitelists the
  /// files it extracts.
  static Future<ReturnResultError?> validZip(String zipPath) async {
    try {
      final File file = File(zipPath);
      if (!await file.exists()) {
        return ReturnResultError('file not found: $zipPath', report: false);
      }
      final InputFileStream input = InputFileStream(zipPath);
      try {
        final Archive archive = ZipDecoder().decodeStream(input);
        final Set<String> known = getZipFileNameList()
            .map((BackupZipFileItem e) => e.fileName)
            .toSet();
        bool foundKnown = false;
        for (final ArchiveFile entry in archive.files) {
          final String name = entry.name.replaceAll('\\', '/');
          if (name.startsWith('/') || name.split('/').contains('..')) {
            return ReturnResultError(
              'invalid zip entry: ${entry.name}',
              report: false,
            );
          }
          final String base = name.split('/').last;
          if (known.contains(base)) {
            foundKnown = true;
          }
        }
        if (!foundKnown) {
          return ReturnResultError(
            'no backup files found in zip',
            report: false,
          );
        }
        return null;
      } finally {
        await input.close();
      }
    } catch (err, stacktrace) {
      return ReturnResultError(
        err.toString(),
        report: false,
        stacktrace: stacktrace,
      );
    }
  }
}
