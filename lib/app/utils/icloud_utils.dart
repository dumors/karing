import 'package:karing/app/runtime/return_result.dart';

/// iCloud backup sync.
///
/// Deliberately disabled in this build (cut by decision): every entry
/// point fails with a clear error and nothing is sent anywhere. The
/// signatures stay so the backup screen compiles unchanged; use WebDAV
/// or LAN sync instead.
class ICloudUtils {
  ICloudUtils._();

  static const String _kDisabled = 'iCloud sync is disabled in this build';

  static Future<ReturnResult<List<String>>> list() async {
    return ReturnResult<List<String>>(
      error: ReturnResultError(_kDisabled, report: false),
    );
  }

  static Future<ReturnResultError?> upload({
    required String relativePath,
    required String localPath,
  }) async {
    return ReturnResultError(_kDisabled, report: false);
  }

  static Future<ReturnResultError?> download({
    required String relativePath,
    required String localPath,
  }) async {
    return ReturnResultError(_kDisabled, report: false);
  }

  static Future<ReturnResultError?> delete(String filename) async {
    return ReturnResultError(_kDisabled, report: false);
  }
}
