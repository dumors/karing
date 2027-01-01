import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/notice_utils.dart';

/// Upstream announcement fetching.
///
/// Deliberately disabled in this build (cut by decision): no request is
/// sent to the upstream notice server. The notice manager treats the
/// error as "nothing new" and retries on its normal schedule.
class KaringUtils {
  KaringUtils._();

  static Future<ReturnResult<RawNoticeItem>> getNotice(
    String url,
    bool checkByProxy,
  ) async {
    return ReturnResult<RawNoticeItem>(
      error: ReturnResultError(
        'notice fetching is disabled in this build',
        report: false,
      ),
    );
  }
}
