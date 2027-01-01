// Subscription acquisition + auto-detection.
//
// tryConvert is the single entry ServerManager.loadFrom uses: it
// obtains the content (remote URL, local file, or pasted content),
// parses it through ProxyConfUtils, applies the group's proxy filter
// and fills the group/diversion items. Failures return a
// ReturnResultError; nothing is faked as usable.
//
// Known limitation: downloading currently goes direct (dart:io
// HttpClient). Honoring ProxyStrategy (download through the running
// core's mixed port) needs VPNService ports, which live in the
// local_services layer; wiring that in is a follow-up, and
// onlyProxy therefore fails loudly instead of silently going direct.
import 'dart:convert';
import 'dart:io';

import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';

class AutoConfUtils {
  /// [urlOrPath] is a subscription URL, a local file path ([local]),
  /// or raw subscription content (share links / base64 / YAML / JSON).
  /// [isUpdate] mirrors the caller's "group already exists" flag.
  static Future<ReturnResultError?> tryConvert(
    String urlOrPath,
    bool local,
    bool isUpdate,
    ServerConfigGroupItem item,
    List<ServerDiversionGroupRuleSetItem> ruleSetItems,
    ServerDiversionGroupItem? diversionGroupItem,
    RemoteContent? remoteContent,
  ) async {
    if (item.decryptPasswordAES.isNotEmpty ||
        item.decryptPasswordAGE.isNotEmpty) {
      return ReturnResultError(
        'encrypted subscription (AES/AGE) is not supported in this build',
      );
    }
    String content;
    Map<String, String> headers = {};
    try {
      if (remoteContent != null && remoteContent.text.isNotEmpty) {
        content = remoteContent.text;
        headers = remoteContent.headers;
      } else if (local) {
        content = await File(urlOrPath).readAsString();
        item.urlOrPath = urlOrPath;
      } else if (urlOrPath.startsWith('http://') ||
          urlOrPath.startsWith('https://')) {
        if (item.proxyStrategy == ProxyStrategy.onlyProxy) {
          return ReturnResultError(
            'download profile failed: ProxyStrategy.onlyProxy needs the '
            'running core, which is not wired into subscription download yet',
          );
        }
        final downloaded = await _download(urlOrPath, item);
        content = downloaded.text;
        headers = downloaded.headers;
        item.urlOrPath = urlOrPath;
        if (remoteContent != null) {
          remoteContent.text = content;
          remoteContent.headers = headers;
        }
      } else {
        // Pasted content (links/base64/YAML/JSON). Not a remote group.
        content = urlOrPath;
        item.urlOrPath = '';
        if (remoteContent != null) remoteContent.text = content;
      }
    } catch (e) {
      return ReturnResultError('download profile failed: $e');
    }

    // Subscription metadata headers.
    final userinfo = headers['subscription-userinfo'];
    if (userinfo != null) {
      item.traffic = ProxyConfUtils.parseTrafficHeader(userinfo);
    }
    final announce = headers['announce'];
    if (announce != null && announce.isNotEmpty) {
      item.announce = _decodeAnnounce(announce);
    }
    if (item.remark.isEmpty) {
      final title = headers['profile-title'];
      if (title != null && title.isNotEmpty) {
        item.remark = _decodeAnnounce(title);
      }
    }

    final SubscriptionParseResult result;
    try {
      result = ProxyConfUtils.parseContent(
        content,
        hint: item.type,
        groupid: item.groupid,
      );
    } on FormatException catch (e) {
      return ReturnResultError(e.message);
    } catch (e) {
      return ReturnResultError('parse profile failed: $e');
    }

    // Apply proxy filter + removal keywords.
    var servers = result.servers
        .where((s) => item.proxyFilter.matches(s))
        .where((s) => !_removedByKeyword(s, item.proxyFilterRemove))
        .toList();
    if (servers.isEmpty) {
      return ReturnResultError(
        'no server left after proxy filter '
        '(parsed ${result.servers.length} servers)',
      );
    }
    for (var i = 0; i < servers.length; i++) {
      servers[i].index = i;
      servers[i].latency = '';
    }
    item.servers = servers;
    if (item.type == SubscriptionLinkType.unknown) {
      item.type = result.detectedType;
    }
    if (result.urltests.isNotEmpty) item.urltests = result.urltests;
    if (result.outboundDns.isNotEmpty && item.outboundDns.isEmpty) {
      item.outboundDns = result.outboundDns;
    }
    for (final ruleset in result.ruleSetItems) {
      if (!ruleSetItems.contains(ruleset)) ruleSetItems.add(ruleset);
    }
    if (diversionGroupItem != null) {
      diversionGroupItem.groups = result.diversionGroups;
    }
    if (result.issues.hasIssues) {
      // Surface skipped/unsupported nodes in the announce slot instead
      // of hiding them; the usable nodes still import.
      final note = result.issues.summary();
      item.announce = (item.announce == null || item.announce!.isEmpty)
          ? note
          : '${item.announce}\n$note';
    }
    return null;
  }

  static bool _removedByKeyword(ProxyConfig server, List<String> keywords) {
    for (final keyword in keywords) {
      final k = keyword.trim();
      if (k.isEmpty) continue;
      if (server.tag.toLowerCase().contains(k.toLowerCase())) return true;
      try {
        if (RegExp(k, caseSensitive: false).hasMatch(server.tag)) return true;
      } catch (_) {}
    }
    return false;
  }

  static String _decodeAnnounce(String value) {
    var text = value.trim();
    if (text.toLowerCase().startsWith('base64:')) {
      text = text.substring('base64:'.length);
      try {
        return utf8.decode(base64.decode(text));
      } catch (_) {
        return text;
      }
    }
    return text;
  }

  static Future<RemoteContent> _download(
    String url,
    ServerConfigGroupItem item,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..userAgent = item.userAgentCompatibles.isNotEmpty
          ? item.userAgentCompatibles.first
          : 'karing/1.2.29';
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.followRedirects = true;
      request.maxRedirects = 5;
      if (item.xhwid) {
        // Device HWID generation lives in the did util; sending a
        // placeholder would be worse than sending nothing.
      }
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        throw HttpException(
          'http statusCode:${response.statusCode}',
          uri: Uri.parse(url),
        );
      }
      final headers = <String, String>{};
      response.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join(';');
      });
      return RemoteContent()
        ..text = body
        ..headers = headers;
    } finally {
      client.close(force: true);
    }
  }
}
