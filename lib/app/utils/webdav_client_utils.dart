import 'dart:io';

import 'package:dio/io.dart';
import 'package:karing/app/runtime/return_result.dart';
import 'package:webdav_client_plus/webdav_client_plus.dart';

/// WebDAV backup sync on top of `webdav_client_plus`.
///
/// [connect] takes an optional proxy in `PROXY host:port` form (the
/// local mixed inbound) so backups can go through the current outbound;
/// null means direct. Only file names in the account root are listed,
/// matching the backup screen.
class WebdavClientUtils {
  WebdavClientUtils._();

  static Future<ReturnResult<WebdavClient>> connect(
    String? proxyUrl,
    String url,
    String user,
    String password,
  ) async {
    try {
      final WebdavClient client = WebdavClient.basicAuth(
        url: url,
        user: user,
        pwd: password,
      );
      client.setConnectTimeout(15000);
      client.setSendTimeout(120000);
      client.setReceiveTimeout(120000);
      if (proxyUrl != null && proxyUrl.isNotEmpty) {
        client.setHttpClientAdapter(
          IOHttpClientAdapter(
            createHttpClient: () {
              final HttpClient httpClient = HttpClient();
              httpClient.findProxy = (Uri uri) => proxyUrl;
              return httpClient;
            },
          ),
        );
      }
      await client.ping();
      return ReturnResult<WebdavClient>(data: client);
    } catch (err, stacktrace) {
      return ReturnResult<WebdavClient>(
        error: ReturnResultError(
          err.toString(),
          report: false,
          stacktrace: stacktrace,
        ),
      );
    }
  }

  /// Whether an error message looks like a server-side WebDAV error
  /// (as opposed to a connectivity failure worth retrying via another
  /// proxy route).
  static bool isInnerError(String message) {
    final String lower = message.toLowerCase();
    return lower.contains('401') ||
        lower.contains('403') ||
        lower.contains('unauthorized') ||
        lower.contains('forbidden') ||
        lower.contains('webdav');
  }

  static Future<ReturnResult<List<String>>> list(WebdavClient client) async {
    try {
      final List<WebdavFile> files = await client.readDir('/');
      final List<String> names = [];
      for (final WebdavFile file in files) {
        if (file.isDir) {
          continue;
        }
        String name = file.name;
        if (name.isEmpty) {
          name = file.path.split('/').where((String e) => e.isNotEmpty).last;
        }
        if (name.isNotEmpty) {
          names.add(name);
        }
      }
      return ReturnResult<List<String>>(data: names);
    } catch (err, stacktrace) {
      return ReturnResult<List<String>>(
        error: ReturnResultError(
          err.toString(),
          report: false,
          stacktrace: stacktrace,
        ),
      );
    }
  }

  static Future<ReturnResultError?> upload(
    WebdavClient client, {
    required String relativePath,
    required String localPath,
  }) async {
    try {
      await client.writeFile(localPath, '/$relativePath');
      return null;
    } catch (err, stacktrace) {
      return ReturnResultError(
        err.toString(),
        report: false,
        stacktrace: stacktrace,
      );
    }
  }

  static Future<ReturnResultError?> download(
    WebdavClient client, {
    required String relativePath,
    required String localPath,
  }) async {
    try {
      await File(localPath).parent.create(recursive: true);
      await client.readFile('/$relativePath', localPath);
      return null;
    } catch (err, stacktrace) {
      return ReturnResultError(
        err.toString(),
        report: false,
        stacktrace: stacktrace,
      );
    }
  }

  static Future<ReturnResultError?> delete(
    WebdavClient client,
    String filename,
  ) async {
    try {
      await client.remove('/$filename');
      return null;
    } catch (err, stacktrace) {
      return ReturnResultError(
        err.toString(),
        report: false,
        stacktrace: stacktrace,
      );
    }
  }
}
