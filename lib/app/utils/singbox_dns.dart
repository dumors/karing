// DNS server model + parsing for the official sing-box core.
//
// The upstream (modified-core) build had a private "batch" DNS server type.
// Official sing-box has no such type, so [SingboxDNSServerBatchOptions] is
// kept only as an in-memory grouping for callers (DNS latency test); it is
// expanded to plain official servers before anything reaches the core
// (see ClashApi.dnsQuery). It must never be serialized into a core config
// as-is: [SingboxDNSServerBatchOptions.toJson] throws to make that loud
// instead of silently producing a config the core rejects / misreads.
import 'package:karing/app/runtime/return_result.dart';

/// How a DNS server's own hostname is resolved (official sing-box
/// `domain_resolver` object form).
class SingboxDNSDomainResolver {
  SingboxDNSDomainResolver({required this.server, this.strategy});

  String server;
  String? strategy;

  Map<String, dynamic> toJson() => {
    'server': server,
    if (strategy != null && strategy!.isNotEmpty) 'strategy': strategy,
  };
}

/// One official sing-box DNS server entry:
/// `{type, tag, server, server_port, path, detour, domain_resolver, tls}`.
/// Types: udp / tcp / tls / https / quic / h3 / local / dhcp / fakeip.
class SingboxDNSServerOptions {
  SingboxDNSServerOptions({
    required this.type,
    required this.tag,
    this.server,
    this.serverPort,
    this.path,
    this.detour,
    this.domainResolver,
    this.tlsServerName,
    this.inet4Range,
    this.inet6Range,
  });

  String type;
  String tag;
  String? server;
  int? serverPort;
  String? path;
  String? detour;
  SingboxDNSDomainResolver? domainResolver;
  String? tlsServerName;
  String? inet4Range;
  String? inet6Range;

  bool get isBatch => false;

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{'type': type, 'tag': tag};
    if (server != null && server!.isNotEmpty) map['server'] = server;
    if (serverPort != null) map['server_port'] = serverPort;
    if (path != null && path!.isNotEmpty) map['path'] = path;
    // A detour to the (empty) built-in direct outbound is the default
    // routing anyway, and official sing-box refuses to START with it
    // ("detour to an empty direct outbound makes no sense") even
    // though `sing-box check` accepts it. Omit it; the in-memory
    // [detour] field stays for latency-test callers.
    if (detour != null && detour!.isNotEmpty && detour != 'direct') {
      map['detour'] = detour;
    }
    if (domainResolver != null &&
        domainResolver!.server.isNotEmpty &&
        domainResolver!.server != tag) {
      map['domain_resolver'] = domainResolver!.toJson();
    }
    if (tlsServerName != null && tlsServerName!.isNotEmpty) {
      map['tls'] = {'enabled': true, 'server_name': tlsServerName};
    }
    if (inet4Range != null) map['inet4_range'] = inet4Range;
    if (inet6Range != null) map['inet6_range'] = inet6Range;
    return map;
  }
}

/// Modified-core "batch" grouping: a tag standing for several servers.
/// NOT an official sing-box type. [servers] entries may be tags of other
/// [SingboxDNSServerOptions] in the same request, or raw DNS URLs (both
/// shapes occur at existing call sites); expansion handles either.
class SingboxDNSServerBatchOptions extends SingboxDNSServerOptions {
  SingboxDNSServerBatchOptions(String tag, {required this.servers})
    : super(type: 'batch', tag: tag);

  List<String> servers;

  @override
  bool get isBatch => true;

  @override
  Map<String, dynamic> toJson() {
    throw UnsupportedError(
      'SingboxDNSServerBatchOptions ($tag) is a modified-core type and has '
      'no official sing-box equivalent; expand it to plain DNS servers '
      'before serializing a core config.',
    );
  }
}

/// Request shape used by the DNS latency test. Official clash_api has no
/// "query with these servers" endpoint, so ClashApi.dnsQuery implements
/// this by resolving through the listed servers itself (see clash_api.dart).
class DNSQueryRequest {
  List<SingboxDNSServerOptions> servers = [];
  String tag = '';
  String domain = '';
  String strategy = '';
}

class DNSQueryResponse {
  int latency = 0;
  String? err;
  List<String> addresses = [];

  void fromJson(Map<String, dynamic> map) {
    latency = (map['latency'] as num?)?.toInt() ?? 0;
    err = map['err'] as String?;
    final addrs = map['addresses'];
    if (addrs is List) {
      addresses = addrs.map((e) => e.toString()).toList();
    }
  }

  Map<String, dynamic> toJson() => {
    'latency': latency,
    if (err != null) 'err': err,
    'addresses': addresses,
  };
}

bool _isIpLiteral(String host) {
  final h = host.replaceAll('[', '').replaceAll(']', '');
  if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(h)) return true;
  return h.contains(':'); // IPv6 literal
}

int _defaultPort(String scheme) {
  switch (scheme) {
    case 'tls':
    case 'quic':
      return 853;
    case 'https':
    case 'h3':
      return 443;
    default:
      return 53;
  }
}

/// Parse one DNS address as typed by the user / stored in settings into an
/// official sing-box DNS server. Accepted forms:
/// `local`, `dhcp://auto`, `fakeip`, `udp://host[:port]`, `tcp://...`,
/// `tls://...`, `https://host/path`, `quic://...`, `h3://...`, and a bare
/// host/IP (treated as udp). Anything else is an explicit error, never a
/// silently-guessed server.
ReturnResult<SingboxDNSServerOptions> SingboxDNSTryParse(
  String url,
  String tag,
  String? detour,
  SingboxDNSDomainResolver? resolver,
) {
  final raw = url.trim();
  if (raw.isEmpty) {
    return ReturnResult(error: ReturnResultError('empty DNS address'));
  }
  if (raw == 'local') {
    return ReturnResult(
      data: SingboxDNSServerOptions(type: 'local', tag: tag, detour: detour),
    );
  }
  if (raw == 'fakeip') {
    return ReturnResult(
      data: SingboxDNSServerOptions(
        type: 'fakeip',
        tag: tag,
        inet4Range: '198.18.0.0/15',
        inet6Range: 'fc00::/18',
      ),
    );
  }
  if (raw.startsWith('dhcp://')) {
    return ReturnResult(
      data: SingboxDNSServerOptions(type: 'dhcp', tag: tag, detour: detour),
    );
  }
  final uri = Uri.tryParse(raw.contains('://') ? raw : 'udp://$raw');
  if (uri == null || uri.host.isEmpty) {
    return ReturnResult(error: ReturnResultError('invalid DNS address: $url'));
  }
  const supported = {'udp', 'tcp', 'tls', 'https', 'quic', 'h3'};
  if (!supported.contains(uri.scheme)) {
    return ReturnResult(
      error: ReturnResultError(
        'unsupported DNS scheme "${uri.scheme}" in "$url" '
        '(official sing-box supports udp/tcp/tls/https/quic/h3/local/dhcp/fakeip)',
      ),
    );
  }
  final host = uri.host;
  final needsTls = {'tls', 'https', 'quic', 'h3'}.contains(uri.scheme);
  return ReturnResult(
    data: SingboxDNSServerOptions(
      type: uri.scheme,
      tag: tag,
      server: host,
      serverPort: uri.hasPort ? uri.port : _defaultPort(uri.scheme),
      path: (uri.scheme == 'https' || uri.scheme == 'h3')
          ? (uri.path.isEmpty ? '/dns-query' : uri.path)
          : null,
      detour: detour,
      // A hostname server needs a resolver; an IP literal does not.
      domainResolver: _isIpLiteral(host) ? null : resolver,
      tlsServerName: needsTls && !_isIpLiteral(host) ? host : null,
    ),
  );
}

/// Parse a list of DNS addresses. Tags are derived from the address so the
/// same address always yields the same tag within one request; duplicates
/// are collapsed. [detour] is the outbound tag these servers are reached
/// through (null = default/direct routing).
ReturnResult<List<SingboxDNSServerOptions>> SingboxDNSTryParseList(
  List<String> urls,
  String? detour,
  SingboxDNSDomainResolver? resolver,
) {
  final result = <SingboxDNSServerOptions>[];
  final seenTags = <String>{};
  for (final url in urls) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) continue;
    final tag = _tagForUrl(trimmed, detour);
    if (!seenTags.add(tag)) continue;
    final parsed = SingboxDNSTryParse(trimmed, tag, detour, resolver);
    if (parsed.error != null) {
      return ReturnResult(error: parsed.error);
    }
    result.add(parsed.data!);
  }
  if (result.isEmpty) {
    return ReturnResult(
      error: ReturnResultError('no valid DNS server in $urls'),
    );
  }
  return ReturnResult(data: result);
}

String _tagForUrl(String url, String? detour) {
  final base = url
      .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return detour == null || detour.isEmpty
      ? 'dns-$base'
      : 'dns-$base-via-$detour';
}
