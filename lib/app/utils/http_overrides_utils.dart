import 'dart:io';

/// Global [HttpOverrides] installed at startup.
///
/// Honors the conventional `http_proxy`/`https_proxy`/`no_proxy`
/// environment variables (desktop users often run the app behind a local
/// proxy, and Dart's HttpClient ignores those variables by default).
/// Certificate validation is left at the platform default.
class HttpOverridesUtils {
  HttpOverridesUtils._();

  static void install() {
    HttpOverrides.global = _EnvProxyHttpOverrides();
  }
}

class _EnvProxyHttpOverrides extends HttpOverrides {
  @override
  String findProxyFromEnvironment(Uri url, Map<String, String>? environment) {
    final env = environment ?? Platform.environment;
    final scheme = url.scheme.toLowerCase();
    final proxy =
        env['${scheme}_proxy'] ??
        env['${scheme.toUpperCase()}_PROXY'] ??
        env['all_proxy'] ??
        env['ALL_PROXY'];
    if (proxy == null || proxy.isEmpty) {
      return 'DIRECT';
    }
    final noProxy = env['no_proxy'] ?? env['NO_PROXY'] ?? '';
    final host = url.host.toLowerCase();
    for (final entry in noProxy.split(',')) {
      final pattern = entry.trim().toLowerCase();
      if (pattern.isEmpty) {
        continue;
      }
      if (pattern == '*' ||
          host == pattern ||
          (pattern.startsWith('.') && host.endsWith(pattern)) ||
          host.endsWith('.$pattern')) {
        return 'DIRECT';
      }
    }
    final uri = Uri.tryParse(proxy.contains('://') ? proxy : 'http://$proxy');
    if (uri == null || uri.host.isEmpty) {
      return 'DIRECT';
    }
    final port = uri.hasPort ? uri.port : 80;
    return 'PROXY ${uri.host}:$port';
  }
}
