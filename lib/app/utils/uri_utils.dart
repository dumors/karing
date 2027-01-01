/// URI parsing helpers.
class UriUtils {
  UriUtils._();

  /// Parses [url], tolerating bare IPv6 hosts.
  ///
  /// DNS server entries are often typed as `udp://2001:db8::1` or
  /// `tls://2001:db8::1:853` without the brackets URI syntax requires;
  /// [Uri.tryParse] rejects or mangles those. This wraps a bare IPv6 host
  /// in brackets first, then parses normally. Returns null when the result
  /// is still not a valid URI.
  static Uri? parseUrlFixIPV6(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final direct = Uri.tryParse(trimmed);
    if (direct != null && direct.hasScheme && direct.host.isNotEmpty) {
      return direct;
    }

    final schemeEnd = trimmed.indexOf('://');
    if (schemeEnd < 0) {
      return direct;
    }
    final rest = trimmed.substring(schemeEnd + 3);
    if (rest.startsWith('[')) {
      return direct;
    }
    // Authority ends at the first path/query/fragment delimiter.
    var authorityEnd = rest.length;
    for (final delimiter in ['/', '?', '#']) {
      final index = rest.indexOf(delimiter);
      if (index >= 0 && index < authorityEnd) {
        authorityEnd = index;
      }
    }
    var authority = rest.substring(0, authorityEnd);
    final suffix = rest.substring(authorityEnd);

    // Strip userinfo, if any.
    var userinfo = '';
    final at = authority.lastIndexOf('@');
    if (at >= 0) {
      userinfo = authority.substring(0, at + 1);
      authority = authority.substring(at + 1);
    }

    if (!authority.contains(':')) {
      return direct;
    }
    // A bare IPv6 literal has at least two colons; a single colon is a
    // host:port pair that Uri already handles. When the last segment
    // looks like a port and the rest still contains a colon, treat the
    // last segment as the port: `2001:db8::1:853` -> `[2001:db8::1]:853`
    // is ambiguous with an address ending in `:853`, but for DNS entries
    // a trailing numeric segment after `::` is far more likely a port
    // only when the address part is already complete. Prefer treating the
    // whole authority as the address (no port) unless it has the form
    // `addr:port` where addr itself parses as IPv6 with a zone-free tail.
    String host = authority;
    String port = '';
    final lastColon = authority.lastIndexOf(':');
    final tail = authority.substring(lastColon + 1);
    final head = authority.substring(0, lastColon);
    if (RegExp(r'^\d+$').hasMatch(tail) &&
        head.contains('::') &&
        !head.endsWith(':')) {
      // e.g. 2001:db8::1:853 -- keep whole thing as address; a real port
      // would have been written with brackets. Only split when head has
      // the full 7 colons of an uncompressed address.
      if (':'.allMatches(head).length >= 7) {
        host = head;
        port = ':$tail';
      }
    }
    final fixed =
        '${trimmed.substring(0, schemeEnd + 3)}$userinfo[$host]$port$suffix';
    return Uri.tryParse(fixed);
  }
}
