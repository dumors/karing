import 'package:flutter/widgets.dart';
import 'package:karing/app/runtime/return_result.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opening URLs outside the app and decorating help/FAQ URLs before they
/// are shown in the in-app webview.
class UrlLauncherUtils {
  UrlLauncherUtils._();

  /// Opens [url] (external browser by default, so the request does not
  /// carry the app's webview identity). Returns an error instead of
  /// throwing when the URL cannot be opened.
  static Future<ReturnResultError?> loadUrl(
    String url, {
    LaunchMode mode = LaunchMode.externalApplication,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasScheme) {
      return ReturnResultError('invalid url: $url');
    }
    try {
      final ok = await launchUrl(uri, mode: mode);
      if (!ok) {
        return ReturnResultError('failed to open url: $url');
      }
      return null;
    } catch (err) {
      return ReturnResultError(err.toString());
    }
  }

  /// Closes any in-app webview opened through url_launcher.
  static void closeWebview() {
    try {
      closeInAppWebView();
    } catch (_) {}
  }

  /// Returns [url] with the `key=value` [query] parameter merged into its
  /// query string (fragment preserved), or null when [url] is not a valid
  /// absolute URL.
  static String? reorganizationUrl(String url, String query) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasScheme) {
      return null;
    }
    final params = Map<String, String>.of(uri.queryParameters);
    for (final pair in query.split('&')) {
      if (pair.isEmpty) {
        continue;
      }
      final eq = pair.indexOf('=');
      if (eq < 0) {
        params[Uri.decodeQueryComponent(pair)] = '';
      } else {
        params[Uri.decodeQueryComponent(pair.substring(0, eq))] =
            Uri.decodeQueryComponent(pair.substring(eq + 1));
      }
    }
    return uri.replace(queryParameters: params).toString();
  }

  /// Prepares a help/FAQ URL for display: tags it with the UI language so
  /// the site can serve the matching translation, and points the fragment
  /// at [anchor] when one is given (FAQ entry for a specific error).
  /// Non-http(s) or unparsable URLs are returned unchanged.
  static Future<String> reorganizationUrlWithAnchor(
    String url, {
    String? anchor,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return url;
    }
    final params = Map<String, String>.of(uri.queryParameters);
    if (!params.containsKey('lang')) {
      try {
        final languageCode =
            WidgetsBinding.instance.platformDispatcher.locale.languageCode;
        if (languageCode.isNotEmpty) {
          params['lang'] = languageCode;
        }
      } catch (_) {}
    }
    return uri
        .replace(
          queryParameters: params.isEmpty ? null : params,
          fragment: (anchor != null && anchor.isNotEmpty)
              ? anchor
              : (uri.fragment.isEmpty ? null : uri.fragment),
        )
        .toString();
  }
}
