import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:karing/app/modules/setting_manager.dart';
import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/app_utils.dart';
import 'package:karing/app/utils/did.dart';
import 'package:karing/app/utils/log.dart';
import 'package:tuple/tuple.dart';

/// HTTP helpers used across the app.
///
/// Requests optionally go through the local mixed inbound: when
/// [proxyPort] is given, traffic is sent to `127.0.0.1:<proxyPort>` as an
/// HTTP proxy (the sing-box mixed inbound speaks both HTTP and SOCKS).
/// Passing a null port means a direct connection, which callers use as a
/// fallback when the proxy path fails.
///
/// NOTE (reconstructed file): the trailing positional parameters of
/// [httpGetRequest] / [httpPostRequest] are null at every call site in
/// the tree, so their original meaning could not be recovered. They are
/// declared as an optional user-agent override and a progress callback;
/// callers passing null are unaffected either way.
class HttpUtils {
  HttpUtils._();

  static const Duration _kDefaultTimeout = Duration(seconds: 15);

  // ---------------------------------------------------------------- UA

  /// All user agents offered in the UI: the built-in compatible list plus
  /// any the user added in settings.
  static List<String> getUserAgents() {
    final List<String> result = List<String>.from(SettingConfig.kUserAgentList);
    for (final String ua in SettingManager.getConfig().userAgents) {
      if (ua.trim().isNotEmpty && !result.contains(ua)) {
        result.add(ua);
      }
    }
    return result;
  }

  /// This app's own user agent, e.g. `Karing/1.2.29.3212`.
  static String _selfUserAgent() {
    return '${AppUtils.getName()}/${AppUtils.getBuildinVersion()}';
  }

  /// Label of the "append our own UA" switch in the user-agent picker.
  static String getUserAgentAppend() {
    return _selfUserAgent();
  }

  /// Full user agent for subscription requests: the compatible agents the
  /// user picked, with our own appended when [compatible] is given.
  static Future<String> getUserAgent({String? compatible}) async {
    final String self = _selfUserAgent();
    if (compatible == null || compatible.trim().isEmpty) {
      return self;
    }
    return '${compatible.trim()}; $self';
  }

  /// Join the picked compatible agents into one header value.
  static String getUserAgentsByUaString(List<String> userAgents) {
    return userAgents
        .map((String e) => e.trim())
        .where((String e) => e.isNotEmpty)
        .join(';');
  }

  /// Short form for list rows: product names only, e.g. `mihomo;FLClash`.
  static String getUserAgentsByUaStringShort(List<String> userAgents) {
    final List<String> names = [];
    for (final String ua in userAgents) {
      String name = ua.trim();
      if (name.isEmpty) {
        continue;
      }
      final int slash = name.indexOf('/');
      if (slash > 0) {
        name = name.substring(0, slash);
      }
      final int space = name.indexOf(' ');
      if (space > 0) {
        name = name.substring(0, space);
      }
      if (!names.contains(name)) {
        names.add(name);
      }
    }
    return names.join(';');
  }

  /// Normalise a stored compatible-UA list: upgrade old built-in names to
  /// their current spelling and drop duplicates / blanks. The second
  /// argument is false at every call site; it is kept for signature
  /// compatibility and currently has no effect.
  static List<String> getUserAgentsByUa(List<String> userAgents, bool append) {
    final List<String> result = [];
    for (String ua in userAgents) {
      ua = ua.trim();
      if (ua.isEmpty) {
        continue;
      }
      ua = SettingConfig.kUserAgentListOldUpgrade[ua] ?? ua;
      if (!result.contains(ua)) {
        result.add(ua);
      }
    }
    return result;
  }

  // ------------------------------------------------------------- client

  static HttpClient _createClient(int? proxyPort, Duration? timeout) {
    final HttpClient client = HttpClient();
    client.connectionTimeout = timeout ?? _kDefaultTimeout;
    client.idleTimeout = const Duration(seconds: 5);
    if (proxyPort != null && proxyPort > 0) {
      client.findProxy = (Uri uri) => 'PROXY 127.0.0.1:$proxyPort';
      final proxy = SettingManager.getConfig().proxy;
      if (proxy.socksLocalUsername.isNotEmpty) {
        client.addProxyCredentials(
          '127.0.0.1',
          proxyPort,
          '',
          HttpClientBasicCredentials(
            proxy.socksLocalUsername,
            proxy.socksLocalPassword,
          ),
        );
      }
    } else {
      client.findProxy = (Uri uri) => 'DIRECT';
    }
    return client;
  }

  static Future<void> _applyHeaders(
    HttpClientRequest request,
    Map<String, String>? headers, {
    String? userAgent,
    bool xhwid = false,
  }) async {
    bool hasUserAgent = false;
    if (headers != null) {
      headers.forEach((String key, String value) {
        if (key.toLowerCase() == HttpHeaders.userAgentHeader) {
          hasUserAgent = true;
        }
        request.headers.set(key, value);
      });
    }
    if (userAgent != null && userAgent.isNotEmpty) {
      request.headers.set(HttpHeaders.userAgentHeader, userAgent);
    } else if (!hasUserAgent) {
      request.headers.set(HttpHeaders.userAgentHeader, _selfUserAgent());
    }
    if (xhwid) {
      // Subscription panels that gate on a hardware id expect this header.
      try {
        request.headers.set('x-hwid', await Did.getDid());
      } catch (_) {
        // A missing device id must not block the request itself.
      }
      request.headers.set('x-device-os', Platform.operatingSystem);
    }
  }

  static ReturnResult<T> _statusError<T>(int statusCode, String body) {
    String message = 'http statuscode:$statusCode';
    final String snippet = body.trim();
    if (snippet.isNotEmpty) {
      message +=
          ' ${snippet.length > 200 ? snippet.substring(0, 200) : snippet}';
    }
    return ReturnResult<T>(error: ReturnResultError(message, report: false));
  }

  // -------------------------------------------------------------- verbs

  /// GET [url]; returns (statusCode, body).
  ///
  /// With [checkStatuscode] (the default) a non-2xx/3xx status is an
  /// error whose message contains the status code. With
  /// [noResponseBody] the body is not read (connectivity probes).
  static Future<ReturnResult<Tuple2<int, String>>> httpGetRequest(
    String url,
    int? proxyPort,
    Map<String, String>? headers,
    Duration? timeout,
    String? userAgent,
    void Function(int received, int total)? onProgress, {
    bool checkStatuscode = true,
    bool noResponseBody = false,
  }) async {
    final HttpClient client = _createClient(proxyPort, timeout);
    try {
      final HttpClientRequest request = await client
          .getUrl(Uri.parse(url))
          .timeout(timeout ?? _kDefaultTimeout);
      await _applyHeaders(request, headers, userAgent: userAgent);
      final HttpClientResponse response = await request.close().timeout(
        timeout ?? _kDefaultTimeout,
      );
      String body = '';
      if (!noResponseBody) {
        final List<int> bytes = [];
        await for (final List<int> chunk in response.timeout(
          timeout ?? _kDefaultTimeout,
        )) {
          bytes.addAll(chunk);
          onProgress?.call(bytes.length, response.contentLength);
        }
        body = utf8.decode(bytes, allowMalformed: true);
      } else {
        await response.drain<void>();
      }
      if (checkStatuscode &&
          (response.statusCode < 200 || response.statusCode >= 400)) {
        return _statusError<Tuple2<int, String>>(response.statusCode, body);
      }
      return ReturnResult<Tuple2<int, String>>(
        data: Tuple2<int, String>(response.statusCode, body),
      );
    } catch (err, stacktrace) {
      return ReturnResult<Tuple2<int, String>>(
        error: ReturnResultError(
          err.toString(),
          report: false,
          stacktrace: stacktrace,
        ),
      );
    } finally {
      client.close(force: true);
    }
  }

  /// POST [body] to [url]; returns (statusCode, responseBody).
  ///
  /// [body] may be a [String], a byte list, or a JSON-encodable object.
  /// The last two positional parameters are null at every call site and
  /// are kept only for signature compatibility.
  static Future<ReturnResult<Tuple2<int, String>>> httpPostRequest(
    String url,
    int? proxyPort,
    Map<String, String>? headers,
    Object? body,
    Duration? timeout,
    String? userAgent,
    void Function(int sent, int total)? onProgress,
    Object? reserved, {
    bool checkStatuscode = true,
  }) async {
    final HttpClient client = _createClient(proxyPort, timeout);
    try {
      final HttpClientRequest request = await client
          .postUrl(Uri.parse(url))
          .timeout(timeout ?? _kDefaultTimeout);
      await _applyHeaders(request, headers, userAgent: userAgent);
      final List<int> payload;
      if (body == null) {
        payload = const [];
      } else if (body is String) {
        payload = utf8.encode(body);
      } else if (body is List<int>) {
        payload = body;
      } else {
        payload = utf8.encode(jsonEncode(body));
        if (request.headers.value(HttpHeaders.contentTypeHeader) == null) {
          request.headers.contentType = ContentType.json;
        }
      }
      request.contentLength = payload.length;
      request.add(payload);
      onProgress?.call(payload.length, payload.length);
      final HttpClientResponse response = await request.close().timeout(
        timeout ?? _kDefaultTimeout,
      );
      final String responseBody = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout ?? _kDefaultTimeout);
      if (checkStatuscode &&
          (response.statusCode < 200 || response.statusCode >= 400)) {
        return _statusError<Tuple2<int, String>>(
          response.statusCode,
          responseBody,
        );
      }
      return ReturnResult<Tuple2<int, String>>(
        data: Tuple2<int, String>(response.statusCode, responseBody),
      );
    } catch (err, stacktrace) {
      return ReturnResult<Tuple2<int, String>>(
        error: ReturnResultError(
          err.toString(),
          report: false,
          stacktrace: stacktrace,
        ),
      );
    } finally {
      client.close(force: true);
    }
  }

  /// HEAD request used to read subscription traffic headers
  /// (`subscription-userinfo` and friends) without downloading the body.
  /// Returns (statusCode, headers). When [xhwid] is set the `x-hwid`
  /// device header is sent, matching panel expectations.
  static Future<ReturnResult<Tuple2<int, HttpHeaders>>> httpHeadRequest(
    Uri uri,
    int? proxyPort,
    String userAgent,
    bool xhwid,
    Duration timeout,
  ) async {
    final HttpClient client = _createClient(proxyPort, timeout);
    try {
      final HttpClientRequest request = await client
          .headUrl(uri)
          .timeout(timeout);
      await _applyHeaders(request, null, userAgent: userAgent, xhwid: xhwid);
      final HttpClientResponse response = await request.close().timeout(
        timeout,
      );
      await response.drain<void>();
      return ReturnResult<Tuple2<int, HttpHeaders>>(
        data: Tuple2<int, HttpHeaders>(response.statusCode, response.headers),
      );
    } catch (err, stacktrace) {
      return ReturnResult<Tuple2<int, HttpHeaders>>(
        error: ReturnResultError(
          err.toString(),
          report: false,
          stacktrace: stacktrace,
        ),
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Download [uri] to [filePath]; returns the response headers.
  ///
  /// The boolean parameter is false at every call site; it is treated as
  /// "resume an existing partial file" when true.
  static Future<ReturnResult<HttpHeaders>> httpDownload(
    Uri uri,
    String filePath,
    int? proxyPort,
    Map<String, String>? headers,
    bool resume,
    Duration? timeout, {
    void Function(int received, int total)? onProgress,
  }) async {
    final HttpClient client = _createClient(proxyPort, timeout);
    try {
      final File file = File(filePath);
      await file.parent.create(recursive: true);
      int existing = 0;
      if (resume && await file.exists()) {
        existing = await file.length();
      }
      final HttpClientRequest request = await client
          .getUrl(uri)
          .timeout(timeout ?? _kDefaultTimeout);
      await _applyHeaders(request, headers);
      if (existing > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$existing-');
      }
      final HttpClientResponse response = await request.close().timeout(
        timeout ?? _kDefaultTimeout,
      );
      if (response.statusCode < 200 || response.statusCode >= 400) {
        final String body = await response.transform(utf8.decoder).join();
        return _statusError<HttpHeaders>(response.statusCode, body);
      }
      final bool append =
          existing > 0 && response.statusCode == HttpStatus.partialContent;
      final IOSink sink = file.openWrite(
        mode: append ? FileMode.append : FileMode.write,
      );
      int received = append ? existing : 0;
      try {
        await for (final List<int> chunk in response) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(
            received,
            response.contentLength > 0
                ? received - chunk.length + response.contentLength
                : -1,
          );
        }
      } finally {
        await sink.close();
      }
      return ReturnResult<HttpHeaders>(data: response.headers);
    } catch (err, stacktrace) {
      Log.w('HttpUtils.httpDownload $uri exception: $err');
      return ReturnResult<HttpHeaders>(
        error: ReturnResultError(
          err.toString(),
          report: false,
          stacktrace: stacktrace,
        ),
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Upload [filePath] as a single-part multipart form (the shape the LAN
  /// sync receiver parses). Returns null on success.
  static Future<ReturnResultError?> httpUpload(
    Uri uri,
    String filePath,
    int? proxyPort,
    Map<String, String>? headers,
  ) async {
    final HttpClient client = _createClient(proxyPort, null);
    try {
      final File file = File(filePath);
      if (!await file.exists()) {
        return ReturnResultError('file not found: $filePath', report: false);
      }
      final String fileName = filePath.split(RegExp(r'[/\\]')).last;
      final String boundary =
          '----karing${DateTime.now().microsecondsSinceEpoch}';
      final List<int> prefix = utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="file"; '
        'filename="$fileName"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n',
      );
      final List<int> suffix = utf8.encode('\r\n--$boundary--\r\n');
      final int fileLength = await file.length();

      final HttpClientRequest request = await client
          .postUrl(uri)
          .timeout(_kDefaultTimeout);
      await _applyHeaders(request, headers);
      request.headers.contentType = ContentType(
        'multipart',
        'form-data',
        parameters: {'boundary': boundary},
      );
      request.contentLength = prefix.length + fileLength + suffix.length;
      request.add(prefix);
      await request.addStream(file.openRead());
      request.add(suffix);
      final HttpClientResponse response = await request.close().timeout(
        const Duration(minutes: 5),
      );
      final String body = await response.transform(utf8.decoder).join();
      if (response.statusCode < 200 || response.statusCode >= 400) {
        return ReturnResultError(
          'http statuscode:${response.statusCode} $body',
          report: false,
        );
      }
      // The LAN receiver answers 200 with {"error":"..."} on failure.
      try {
        final dynamic decoded = jsonDecode(body);
        if (decoded is Map && (decoded['error']?.toString() ?? '').isNotEmpty) {
          return ReturnResultError(decoded['error'].toString(), report: false);
        }
      } catch (_) {
        // Non-JSON success bodies are fine.
      }
      return null;
    } catch (err, stacktrace) {
      return ReturnResultError(
        err.toString(),
        report: false,
        stacktrace: stacktrace,
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Fetch a page and return its `<title>` (website name for a profile).
  static Future<ReturnResult<String>> httpGetTitle(
    String url,
    String userAgent,
  ) async {
    final ReturnResult<Tuple2<int, String>> result = await httpGetRequest(
      url,
      null,
      null,
      const Duration(seconds: 10),
      userAgent.isEmpty ? null : userAgent,
      null,
      checkStatuscode: false,
    );
    if (result.error != null) {
      return ReturnResult<String>(error: result.error);
    }
    final String body = result.data?.item2 ?? '';
    final RegExpMatch? match = RegExp(
      r'<title[^>]*>(.*?)</title>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(body);
    String title = match?.group(1)?.trim() ?? '';
    title = title
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'");
    if (title.isEmpty) {
      return ReturnResult<String>(
        error: ReturnResultError('title not found', report: false),
      );
    }
    return ReturnResult<String>(data: title);
  }
}
