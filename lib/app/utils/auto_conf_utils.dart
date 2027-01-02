// Subscription acquisition + auto-detection.
//
// tryConvert is the single entry ServerManager.loadFrom uses: it
// obtains the content (remote URL, local file, or pasted content),
// parses it through ProxyConfUtils, applies the group's proxy filter
// and fills the group/diversion items. Failures return a
// ReturnResultError; nothing is faked as usable.
//
// Panel subscriptions are served in different formats depending on
// the User-Agent; an unrecognized UA often gets an HTML page or a
// format we cannot parse. Remote downloads therefore retry with a
// list of well-known client UAs until one returns parseable
// content, and remember the UA that worked in
// item.userAgentCompatibles so the next update goes straight to it.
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

/// Downloads [url] with [userAgent]. Injectable for tests.
typedef SubscriptionDownloader =
    Future<RemoteContent> Function(String url, String userAgent);

class AutoConfUtils {
  /// Fallback UAs tried (in order) when the selected UA's response
  /// does not parse. Mirrors SettingConfig.kUserAgentList values;
  /// duplicated here to avoid importing the settings layer.
  static const List<String> kFallbackUserAgents = [
    'mihomo/1.19.28',
    'clash-verge',
    'ClashMeta',
    'sing-box 1.14.0',
    'v2ray',
    'karing/1.2.29', // panel format detection only, not our version
  ];

  /// Candidate UAs for [item]: user-selected compatibles first, then
  /// the fallbacks, de-duplicated, order preserved.
  static List<String> candidateUserAgents(ServerConfigGroupItem item) {
    final seen = <String>{};
    final out = <String>[];
    for (final ua in [...item.userAgentCompatibles, ...kFallbackUserAgents]) {
      final trimmed = ua.trim();
      if (trimmed.isEmpty || !seen.add(trimmed)) continue;
      out.add(trimmed);
    }
    return out;
  }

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
    RemoteContent? remoteContent, {
    SubscriptionDownloader? downloadOverride,
  }) async {
    if (item.decryptPasswordAES.isNotEmpty ||
        item.decryptPasswordAGE.isNotEmpty) {
      return ReturnResultError(
        'encrypted subscription (AES/AGE) is not supported in this build',
      );
    }

    final isRemoteUrl =
        !local &&
        (remoteContent == null || remoteContent.text.isEmpty) &&
        (urlOrPath.startsWith('http://') || urlOrPath.startsWith('https://'));

    if (isRemoteUrl) {
      if (item.proxyStrategy == ProxyStrategy.onlyProxy) {
        return ReturnResultError(
          'download profile failed: ProxyStrategy.onlyProxy needs the '
          'running core, which is not wired into subscription download yet',
        );
      }
      return _tryConvertRemote(
        urlOrPath,
        item,
        ruleSetItems,
        diversionGroupItem,
        remoteContent,
        downloadOverride,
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
      } else {
        // Pasted content (links/base64/YAML/JSON). Not a remote group.
        content = urlOrPath;
        item.urlOrPath = '';
        if (remoteContent != null) remoteContent.text = content;
      }
    } catch (e) {
      return ReturnResultError('download profile failed: $e');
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
    return _applyResult(
      result,
      headers,
      item,
      ruleSetItems,
      diversionGroupItem,
    );
  }

  /// Remote path: try each candidate UA until one downloads AND
  /// parses; remember the winning UA on the item.
  static Future<ReturnResultError?> _tryConvertRemote(
    String url,
    ServerConfigGroupItem item,
    List<ServerDiversionGroupRuleSetItem> ruleSetItems,
    ServerDiversionGroupItem? diversionGroupItem,
    RemoteContent? remoteContent,
    SubscriptionDownloader? downloadOverride,
  ) async {
    final attempts = <String>[];
    for (final ua in candidateUserAgents(item)) {
      final RemoteContent downloaded;
      try {
        downloaded = downloadOverride != null
            ? await downloadOverride(url, ua)
            : await _download(url, item, ua);
      } catch (e) {
        attempts.add('UA "$ua": download failed (${_shortError(e)})');
        continue;
      }
      if (downloaded.statusCode != 0 && downloaded.statusCode != 200) {
        attempts.add(
          'UA "$ua": HTTP ${downloaded.statusCode}'
          '${_contentDiag(downloaded)}',
        );
        continue;
      }
      final SubscriptionParseResult result;
      try {
        result = ProxyConfUtils.parseContent(
          downloaded.text,
          hint: item.type,
          groupid: item.groupid,
        );
      } on FormatException catch (e) {
        attempts.add(
          'UA "$ua": HTTP ${downloaded.statusCode == 0 ? 200 : downloaded.statusCode}'
          '${_contentDiag(downloaded)}; ${e.message}',
        );
        continue;
      } catch (e) {
        attempts.add('UA "$ua": parse failed (${_shortError(e)})');
        continue;
      }
      // Parsed. Remember this UA first so the next update uses it
      // directly, then apply (filter etc.) exactly once.
      item.userAgentCompatibles = [
        ua,
        ...item.userAgentCompatibles.where((e) => e.trim() != ua),
      ];
      item.urlOrPath = url;
      if (remoteContent != null) {
        remoteContent.text = downloaded.text;
        remoteContent.headers = downloaded.headers;
        remoteContent.statusCode = downloaded.statusCode;
        remoteContent.contentType = downloaded.contentType;
      }
      return _applyResult(
        result,
        downloaded.headers,
        item,
        ruleSetItems,
        diversionGroupItem,
      );
    }
    return ReturnResultError(
      '订阅导入失败：换了 ${attempts.length} 个 User-Agent 都没拿到'
      '可识别的订阅内容，请确认链接有效、未过期。尝试记录：\n'
      '${attempts.join('\n')}',
    );
  }

  static ReturnResultError? _applyResult(
    SubscriptionParseResult result,
    Map<String, String> headers,
    ServerConfigGroupItem item,
    List<ServerDiversionGroupRuleSetItem> ruleSetItems,
    ServerDiversionGroupItem? diversionGroupItem,
  ) {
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

  /// Sanitized one-line diagnostic: content type + short redacted
  /// snippet. Never includes the full body, node credentials or
  /// long token-like strings.
  static String _contentDiag(RemoteContent content) {
    final parts = <String>[];
    if (content.contentType.isNotEmpty) {
      parts.add('type=${content.contentType}');
    }
    final snippet = _redactedSnippet(content.text);
    if (snippet.isNotEmpty) parts.add('开头: $snippet');
    return parts.isEmpty ? '' : ' (${parts.join(', ')})';
  }

  static String _redactedSnippet(String text) {
    var snippet = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (snippet.length > 80) snippet = snippet.substring(0, 80);
    // Redact UUIDs, long token-like runs and URL query strings.
    snippet = snippet.replaceAll(
      RegExp(
        r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}',
      ),
      '***',
    );
    snippet = snippet.replaceAll(RegExp(r'[A-Za-z0-9_\-+/=]{24,}'), '***');
    snippet = snippet.replaceAll(RegExp(r'\?[^\s]*'), '?***');
    return snippet;
  }

  static String _shortError(Object e) {
    var text = e.toString().replaceAll(RegExp(r'\s+'), ' ');
    // HttpException messages can embed the full URL incl. token.
    text = text.replaceAll(RegExp(r'https?://[^\s,)]+'), '<url>');
    if (text.length > 120) text = text.substring(0, 120);
    return text;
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
    String userAgent,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..userAgent = userAgent;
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
      final headers = <String, String>{};
      response.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join(';');
      });
      // Non-200 is returned, not thrown, so the caller can record
      // the status and retry with the next UA.
      return RemoteContent()
        ..text = body
        ..headers = headers
        ..statusCode = response.statusCode
        ..contentType = response.headers.contentType?.mimeType ?? '';
    } finally {
      client.close(force: true);
    }
  }
}
