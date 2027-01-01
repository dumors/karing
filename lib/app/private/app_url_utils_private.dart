import 'package:tuple/tuple.dart';

/// Provider-panel ("board") private endpoints.
///
/// Deliberately disabled in this build (cut by decision): no upstream
/// panel server is contacted. The URL builders return empty URLs, so
/// the callers' HTTP requests fail immediately and they fall back to
/// their cached / empty state. Signatures stay so callers compile
/// unchanged.
///
/// NOTE: this directory is gitignored upstream (`/lib/app/private`);
/// the fork needs that rule removed or these files force-added.
class AppUrlUtilsPrivate {
  AppUrlUtilsPrivate._();

  static Future<Map<String, List<String>>> parseLifeline(
    String appName,
    dynamic lifeline,
  ) async {
    return {};
  }
}

class BoardProviderPrivate {
  BoardProviderPrivate._();

  static const Tuple3<String, String, dynamic> _disabled =
      Tuple3<String, String, dynamic>('', '', '');

  static Tuple3<String, String, dynamic> getBycodeUrlAndBody({
    required String app,
    required String version,
    required String? did,
    required String code,
  }) {
    return _disabled;
  }

  static Tuple3<String, String, dynamic> getNoticePushUrlAndBody({
    required String app,
    required String version,
    required String? did,
    required String pid,
  }) {
    return _disabled;
  }

  static Tuple3<String, String, dynamic> getNotifyIntegrationUrlAndBody({
    required String app,
    required String version,
    required String? did,
    required String url,
    required String type,
  }) {
    return _disabled;
  }
}
