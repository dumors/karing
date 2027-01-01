import 'dart:io';

import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/http_utils.dart';

/// File download entry point used by the auto-update flow.
///
/// NOTE (reconstructed file): the boolean parameter is false at the
/// only call site; it is forwarded to [HttpUtils.httpDownload] as the
/// resume flag.
class DownloadUtils {
  DownloadUtils._();

  static Future<ReturnResult<HttpHeaders>> downloadWithPort(
    Uri uri,
    String downloadPath,
    Map<String, String>? headers,
    bool resume,
    int? port,
  ) {
    return HttpUtils.httpDownload(
      uri,
      downloadPath,
      port,
      headers,
      resume,
      const Duration(minutes: 10),
    );
  }
}
