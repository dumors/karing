import 'dart:convert';

/// One announcement item (app notice / provider notice share the shape).
class RawNoticeItem {
  String updateTime = '';
  String expireTime = '';
  String title = '';
  String content = '';
  String url = '';

  RawNoticeItem();

  Map<String, dynamic> toJson() => {
    'update_time': updateTime,
    'expire_time': expireTime,
    'title': title,
    'content': content,
    'url': url,
  };

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) {
      return;
    }
    updateTime = (map['update_time'] ?? map['updateTime'] ?? '').toString();
    expireTime = (map['expire_time'] ?? map['expireTime'] ?? '').toString();
    title = (map['title'] ?? '').toString();
    content = (map['content'] ?? '').toString();
    url = (map['url'] ?? '').toString();
  }
}

/// Announcement parsing. Parsing itself is local; fetching is disabled
/// (see KaringUtils.getNotice).
class NoticeUtils {
  NoticeUtils._();

  static Future<RawNoticeItem?> parseNotice(String body) async {
    try {
      final dynamic decoded = jsonDecode(body);
      if (decoded is Map) {
        final RawNoticeItem item = RawNoticeItem();
        item.fromJson(Map<String, dynamic>.from(decoded));
        return item;
      }
      if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
        final RawNoticeItem item = RawNoticeItem();
        item.fromJson(Map<String, dynamic>.from(decoded.first as Map));
        return item;
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
