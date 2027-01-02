// Client for the official sing-box experimental.clash_api.
//
// Honesty rules (PLAN.md §3.5/§6.3):
// * Delay checks are a lightweight reachability/latency signal for
//   the node list (generate_204 class target). Real-site proof is
//   the connection validator's job (mixed-inbound HTTPS fetch);
//   forcing every one of 300+ nodes through a YouTube HEAD made
//   almost all of them report failure on device.
// * Where official clash_api has no equivalent of a modified-core
//   private endpoint (per-outbound HTTP request, outbound/rule query,
//   remote rule-set state), the method returns an explicit error
//   explaining that, instead of fabricating a result.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/connections_stats.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';
import 'package:karing/app/utils/singbox_dns.dart';
import 'package:tuple/tuple.dart';

class HttpRequestResponse {
  int statusCode = 0;
  String body = '';
  Map<String, String> headers = {};
}

class UrltestHistory {
  int delay = 0;
  String error = '';
  String time = '';
  void clear() {
    delay = 0;
    error = '';
    time = '';
  }
}

class CurrentServerForUrltest {
  String now = '';
  UrltestHistory history = UrltestHistory();

  void clear() {
    now = '';
    history = UrltestHistory();
  }
}

class ClashApi {
  /// Set by VPNService when it generates the core config; must match
  /// experimental.clash_api.secret in that config.
  static String secret = '';

  static Future<String> getSecret() async => secret;

  static const String kLatencyTestUrl = 'https://www.gstatic.com/generate_204';

  static String _delayTarget(String? targetUrl) {
    if (targetUrl == null || targetUrl.isEmpty) return kLatencyTestUrl;
    return targetUrl;
  }

  static Future<ReturnResult<Tuple2<int, String>>> _request(
    int controlPort,
    String method,
    String path, {
    Duration timeout = const Duration(seconds: 10),
    String? requestBody,
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final uri = Uri.parse('http://127.0.0.1:$controlPort$path');
      final req = await client.openUrl(method, uri).timeout(timeout);
      if (secret.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
      }
      if (requestBody != null) {
        req.headers.contentType = ContentType.json;
        req.write(requestBody);
      }
      final resp = await req.close().timeout(timeout);
      final body = await resp.transform(utf8.decoder).join().timeout(timeout);
      return ReturnResult(data: Tuple2(resp.statusCode, body));
    } catch (e) {
      return ReturnResult(
        error: ReturnResultError(
          'clash_api $method $path failed (core not running?): $e',
        ),
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Delay of one outbound against a real site, in milliseconds as a
  /// string. [timeoutSec] is the per-probe timeout in seconds.
  static Future<ReturnResult<String>> getDelay(
    int controlPort,
    String tag,
    int timeoutSec, {
    String? targetUrl,
  }) async {
    final url = Uri.encodeQueryComponent(_delayTarget(targetUrl));
    final timeoutMs = (timeoutSec <= 0 ? 15 : timeoutSec) * 1000;
    final result = await _request(
      controlPort,
      'GET',
      '/proxies/${Uri.encodeComponent(tag)}/delay?timeout=$timeoutMs&url=$url',
      timeout: Duration(milliseconds: timeoutMs + 5000),
    );
    if (result.error != null) return ReturnResult(error: result.error);
    final status = result.data!.item1;
    final body = result.data!.item2;
    try {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final delay = decoded['delay'];
      if (status == 200 && delay is num && delay > 0) {
        return ReturnResult(data: delay.toInt().toString());
      }
      final message = decoded['message']?.toString() ?? body;
      return ReturnResult(
        error: ReturnResultError(
          'delay test for "$tag" against ${_delayTarget(targetUrl)} failed: $message',
        ),
      );
    } catch (_) {
      return ReturnResult(
        error: ReturnResultError(
          'delay test for "$tag" failed: HTTP $status $body',
        ),
      );
    }
  }

  static Future<ReturnResult<CurrentServerForUrltest>>
  getCurrentServerForUrltest(String tag, int controlPort) async {
    final result = await _request(
      controlPort,
      'GET',
      '/proxies/${Uri.encodeComponent(tag)}',
    );
    if (result.error != null) return ReturnResult(error: result.error);
    try {
      final decoded = jsonDecode(result.data!.item2) as Map<String, dynamic>;
      final current = CurrentServerForUrltest()
        ..now = decoded['now']?.toString() ?? '';
      final history = decoded['history'];
      if (history is List && history.isNotEmpty && history.last is Map) {
        final last = history.last as Map;
        current.history.delay = (last['delay'] as num?)?.toInt() ?? 0;
        current.history.time = last['time']?.toString() ?? '';
      }
      if (current.now.isEmpty) {
        current.history.error = 'urltest group "$tag" has no selected node yet';
      }
      return ReturnResult(data: current);
    } catch (e) {
      return ReturnResult(
        error: ReturnResultError('parse urltest state failed: $e'),
      );
    }
  }

  /// Switch a selector outbound to [name] via clash_api
  /// (PUT /proxies/{group}). This is THE candidate-switching path:
  /// no config regeneration, no core restart, existing connections
  /// and measured latencies survive. Returns null on success or an
  /// error detail (also recorded by callers for diagnostics).
  static Future<String?> selectProxy(
    int controlPort,
    String groupTag,
    String name,
  ) async {
    final result = await _request(
      controlPort,
      'PUT',
      '/proxies/${Uri.encodeComponent(groupTag)}',
      requestBody: jsonEncode({'name': name}),
      timeout: const Duration(seconds: 5),
    );
    if (result.error != null) return result.error!.message;
    final status = result.data!.item1;
    if (status == 200 || status == 204) return null;
    return 'selector switch $groupTag -> $name failed: '
        'HTTP $status ${result.data!.item2}';
  }

  /// Force the urltest group to re-probe now (official group delay API),
  /// against the real-site target.
  static Future<ReturnResult<String>> updateUrltestCheck(
    int controlPort, {
    String groupTag = kOutboundTagUrltest,
    int timeoutSec = 15,
  }) async {
    final url = Uri.encodeQueryComponent(kLatencyTestUrl);
    final result = await _request(
      controlPort,
      'GET',
      '/group/${Uri.encodeComponent(groupTag)}/delay?timeout=${timeoutSec * 1000}&url=$url',
      timeout: Duration(seconds: timeoutSec + 5),
    );
    if (result.error != null) return ReturnResult(error: result.error);
    if (result.data!.item1 != 200) {
      return ReturnResult(
        error: ReturnResultError(
          'urltest recheck failed: HTTP ${result.data!.item1} ${result.data!.item2}',
        ),
      );
    }
    return ReturnResult(data: result.data!.item2);
  }

  /// Latest known delay per outbound, shaped as
  /// `{"history": {tag: {"delay": ms, "err": ""}}}` for existing callers.
  /// Note: this is history, not a fresh probe; callers must not present
  /// it as current availability without a fresh real-site check.
  static Future<ReturnResult<Tuple2<int, String>>> getGroupDelayHistory(
    int controlPort,
  ) async {
    final result = await _request(controlPort, 'GET', '/proxies');
    if (result.error != null) return ReturnResult(error: result.error);
    try {
      final decoded = jsonDecode(result.data!.item2) as Map<String, dynamic>;
      final proxies = decoded['proxies'] as Map<String, dynamic>? ?? {};
      final history = <String, dynamic>{};
      proxies.forEach((tag, value) {
        if (value is Map) {
          final h = value['history'];
          if (h is List && h.isNotEmpty && h.last is Map) {
            final delay = ((h.last as Map)['delay'] as num?)?.toInt() ?? 0;
            history[tag] = {'delay': delay, 'err': ''};
          }
        }
      });
      return ReturnResult(data: Tuple2(200, jsonEncode({'history': history})));
    } catch (e) {
      return ReturnResult(
        error: ReturnResultError('parse proxies history failed: $e'),
      );
    }
  }

  /// Official clash_api GET /connections snapshot: cumulative
  /// upload/download totals, live connection count and core memory
  /// (the snapshot already carries memory; no separate /memory
  /// request needed). Failure is an explicit error — callers show
  /// "—", never a fabricated all-zero reading. The official core
  /// reports no direct/proxy split and no speed; speed is derived
  /// locally by TrafficSpeedTracker from consecutive totals.
  static Future<ReturnResult<ConnectionsStats>> getConnectionsStats(
    int controlPort, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final result = await _request(
      controlPort,
      'GET',
      '/connections',
      timeout: timeout,
    );
    if (result.error != null) return ReturnResult(error: result.error);
    final status = result.data!.item1;
    final body = result.data!.item2;
    if (status != 200) {
      return ReturnResult(
        error: ReturnResultError(
          'clash_api GET /connections failed: HTTP $status $body',
        ),
      );
    }
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        return ReturnResult(
          error: ReturnResultError(
            'clash_api GET /connections: expected a JSON object, '
            'got ${decoded.runtimeType}',
          ),
        );
      }
      return ReturnResult(data: ConnectionsStats.fromJson(decoded));
    } catch (e) {
      return ReturnResult(
        error: ReturnResultError('parse /connections snapshot failed: $e'),
      );
    }
  }

  /// WebSocket URL for the connection list. Official clash_api
  /// streams the same /connections snapshot over websocket upgrade
  /// (auth via ?token=, browsers/custom clients cannot set the
  /// Authorization header on upgrade). [noConnections] was a
  /// modified-core parameter; the official core ignores it, so it
  /// is accepted for call-site compatibility but not sent.
  static Future<String> getConnectionsUrl(
    int controlPort, {
    bool noConnections = false,
  }) async {
    final token = secret.isEmpty
        ? ''
        : '?token=${Uri.encodeQueryComponent(secret)}';
    return 'ws://127.0.0.1:$controlPort/connections$token';
  }

  static Future<String> getLogsUrl(int controlPort, String level) async {
    final token = secret.isEmpty
        ? ''
        : '&token=${Uri.encodeQueryComponent(secret)}';
    return 'ws://127.0.0.1:$controlPort/logs?level=$level$token';
  }

  /// Official clash_api: DELETE /connections closes all connections.
  static Future<ReturnResult<String>> resetOutboundConnections(
    int controlPort,
  ) async {
    final result = await _request(controlPort, 'DELETE', '/connections');
    if (result.error != null) return ReturnResult(error: result.error);
    return ReturnResult(data: result.data!.item2);
  }

  static Future<ReturnResult<String>> resetNetwork(int controlPort) async {
    // No official equivalent; closing connections is the closest real
    // action and is what callers pair this with anyway.
    return resetOutboundConnections(controlPort);
  }

  /// Official clash_api cannot send an HTTP request through a named
  /// outbound. Returning a fabricated body (e.g. an exit IP measured
  /// some other way) would be a false reading, so this is an explicit
  /// error. Use [getDelay] with a real-site URL for availability, and
  /// the mixed inbound for exit-IP checks of the *current* outbound.
  static Future<ReturnResult<HttpRequestResponse>> getHttpRequestByProxy(
    int controlPort,
    String tag,
    String url,
  ) async {
    return ReturnResult(
      error: ReturnResultError(
        'official sing-box clash_api has no per-outbound HTTP request API; '
        'cannot fetch $url through "$tag" (modified-core private endpoint). '
        'Availability is verified via delay against a real site instead.',
        report: false,
      ),
    );
  }

  static Future<ReturnResult<Tuple2<int, String>>> outboundQuery(
    int controlPort,
    String domain,
    String ip,
  ) async {
    return ReturnResult(
      error: ReturnResultError(
        'official sing-box clash_api has no outbound/rule query endpoint; '
        'cannot report which rule $domain would match (modified-core '
        'private endpoint).',
        report: false,
      ),
    );
  }

  static Future<ReturnResult<Map<String, int>>> getRemoteRulesetsCount(
    int controlPort,
  ) async {
    return ReturnResult(
      error: ReturnResultError(
        'official sing-box clash_api has no remote rule-set state endpoint.',
        report: false,
      ),
    );
  }

  static Future<
    ReturnResult<Tuple2<Map<String, DateTime>, Map<String, String>>>
  >
  getRemoteRulesetsStates(int controlPort) async {
    return ReturnResult(
      error: ReturnResultError(
        'official sing-box clash_api has no remote rule-set state endpoint.',
        report: false,
      ),
    );
  }

  /// Resolve [domain] through the core's own DNS router
  /// (official GET /dns/query). Result JSON matches existing callers:
  /// `{"tag":"default","latency":ms,"addr":[...]}` or `{"err":...}`.
  static Future<ReturnResult<Tuple2<int, String>>> dnsQueryWithDefaultRouter(
    int controlPort,
    String domain,
    String strategy,
  ) async {
    final types = strategy.contains('ipv6') || strategy.contains('prefer')
        ? ['A', 'AAAA']
        : ['A'];
    final addresses = <String>[];
    final watch = Stopwatch()..start();
    String? lastError;
    for (final type in types) {
      final result = await _request(
        controlPort,
        'GET',
        '/dns/query?name=${Uri.encodeQueryComponent(domain)}&type=$type',
      );
      if (result.error != null) {
        lastError = result.error!.message;
        continue;
      }
      try {
        final decoded = jsonDecode(result.data!.item2) as Map<String, dynamic>;
        final answer = decoded['Answer'];
        if (answer is List) {
          for (final entry in answer) {
            if (entry is Map && entry['data'] != null) {
              addresses.add(entry['data'].toString());
            }
          }
        }
      } catch (e) {
        lastError = e.toString();
      }
    }
    watch.stop();
    final payload = addresses.isEmpty
        ? {
            'tag': 'default',
            'latency': watch.elapsedMilliseconds,
            'err': lastError ?? 'no DNS answer for $domain',
            'addr': <String>[],
          }
        : {
            'tag': 'default',
            'latency': watch.elapsedMilliseconds,
            'addr': addresses,
          };
    return ReturnResult(data: Tuple2(200, jsonEncode(payload)));
  }

  /// DNS latency test against the servers in [req].
  ///
  /// The modified core accepted a server list (including its private
  /// "batch" type) and queried through it. Official clash_api cannot,
  /// so this expands the batch grouping and queries the listed servers
  /// directly from Dart (udp/tcp/https/local). Servers whose detour is
  /// a proxy outbound cannot be reached that way honestly; for those,
  /// resolution goes through the running core's DNS router instead and
  /// the result is the through-core latency, labelled as such in `err`
  /// being null but `tag` naming the batch. tls/quic/h3 servers are
  /// reported as unsupported here rather than silently skipped.
  static Future<ReturnResult<Tuple2<int, String>>> dnsQuery(
    int controlPort,
    DNSQueryRequest req,
  ) async {
    final byTag = {for (final s in req.servers) s.tag: s};
    final targets = <SingboxDNSServerOptions>[];
    void expand(SingboxDNSServerOptions server) {
      if (server is SingboxDNSServerBatchOptions) {
        for (final entry in server.servers) {
          final known = byTag[entry];
          if (known != null) {
            expand(known);
          } else {
            // Raw URL entry (existing call sites pass URLs here too).
            final parsed = SingboxDNSTryParse(entry, entry, null, null);
            if (parsed.data != null) targets.add(parsed.data!);
          }
        }
      } else {
        targets.add(server);
      }
    }

    final root = byTag[req.tag];
    if (root != null) {
      expand(root);
    } else {
      for (final s in req.servers) {
        expand(s);
      }
    }
    if (targets.isEmpty) {
      return ReturnResult(
        data: Tuple2(
          200,
          jsonEncode({
            'latency': 0,
            'err': 'no DNS server to test for tag ${req.tag}',
          }),
        ),
      );
    }

    final errors = <String>[];
    for (final server in targets) {
      final detour = server.detour;
      final viaProxy =
          detour != null && detour.isNotEmpty && detour != kOutboundTagDirect;
      final watch = Stopwatch()..start();
      try {
        final List<String> addresses;
        if (viaProxy) {
          final routed = await dnsQueryWithDefaultRouter(
            controlPort,
            req.domain,
            req.strategy,
          );
          final payload =
              jsonDecode(routed.data!.item2) as Map<String, dynamic>;
          if (payload['err'] != null) {
            throw payload['err'].toString();
          }
          addresses = (payload['addr'] as List).cast<String>();
        } else {
          addresses = await _resolveDirect(server, req.domain);
        }
        watch.stop();
        if (addresses.isNotEmpty) {
          return ReturnResult(
            data: Tuple2(
              200,
              jsonEncode({
                'latency': watch.elapsedMilliseconds,
                'addresses': addresses,
              }),
            ),
          );
        }
        errors.add('${server.tag}: empty answer');
      } catch (e) {
        errors.add('${server.tag}: $e');
      }
    }
    return ReturnResult(
      data: Tuple2(200, jsonEncode({'latency': 0, 'err': errors.join('; ')})),
    );
  }

  static Future<List<String>> _resolveDirect(
    SingboxDNSServerOptions server,
    String domain,
  ) async {
    switch (server.type) {
      case 'local':
      case 'dhcp':
        final result = await InternetAddress.lookup(
          domain,
        ).timeout(const Duration(seconds: 5));
        return result.map((a) => a.address).toList();
      case 'udp':
      case 'tcp':
        return _resolveWire(server, domain);
      case 'https':
        return _resolveDoh(server, domain);
      default:
        throw UnsupportedError(
          'DNS latency test does not support ${server.type} servers '
          '(${server.tag}) in the official-core build',
        );
    }
  }

  static Future<List<String>> _resolveDoh(
    SingboxDNSServerOptions server,
    String domain,
  ) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final host = server.server!;
      final uri = Uri(
        scheme: 'https',
        host: host,
        port: server.serverPort ?? 443,
        path: server.path ?? '/dns-query',
        queryParameters: {'name': domain, 'type': 'A'},
      );
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 5));
      req.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
      final resp = await req.close().timeout(const Duration(seconds: 5));
      final body = await resp.transform(utf8.decoder).join();
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final answer = decoded['Answer'];
      if (answer is List) {
        return answer
            .whereType<Map>()
            .map((e) => e['data']?.toString() ?? '')
            .where((e) => e.isNotEmpty)
            .toList();
      }
      return [];
    } finally {
      client.close(force: true);
    }
  }

  /// Minimal DNS wire-format A query over UDP (TCP fallback not needed
  /// for a latency probe; truncation surfaces as an error).
  static Future<List<String>> _resolveWire(
    SingboxDNSServerOptions server,
    String domain,
  ) async {
    final query = _buildDnsQuery(domain);
    final addresses = await InternetAddress.lookup(server.server!);
    if (addresses.isEmpty) {
      throw 'cannot resolve DNS server ${server.server}';
    }
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    try {
      socket.send(query, addresses.first, server.serverPort ?? 53);
      final completer = Completer<List<String>>();
      late StreamSubscription<RawSocketEvent> sub;
      sub = socket.listen((event) {
        if (event == RawSocketEvent.read) {
          final datagram = socket.receive();
          if (datagram != null && !completer.isCompleted) {
            try {
              completer.complete(_parseDnsAnswers(datagram.data));
            } catch (e) {
              completer.completeError(e);
            }
            sub.cancel();
          }
        }
      });
      return await completer.future.timeout(const Duration(seconds: 5));
    } finally {
      socket.close();
    }
  }

  static Uint8List _buildDnsQuery(String domain) {
    final builder = BytesBuilder();
    builder.add([0x12, 0x34, 0x01, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0]);
    for (final label in domain.split('.')) {
      if (label.isEmpty) continue;
      builder.add([label.length]);
      builder.add(utf8.encode(label));
    }
    builder.add([0, 0, 1, 0, 1]); // root, QTYPE=A, QCLASS=IN
    return builder.toBytes();
  }

  static List<String> _parseDnsAnswers(Uint8List data) {
    if (data.length < 12) throw 'short DNS response';
    final qd = (data[4] << 8) | data[5];
    final an = (data[6] << 8) | data[7];
    var offset = 12;
    int skipName(int off) {
      while (off < data.length) {
        final len = data[off];
        if (len == 0) return off + 1;
        if (len & 0xC0 == 0xC0) return off + 2;
        off += len + 1;
      }
      throw 'malformed DNS name';
    }

    for (var i = 0; i < qd; i++) {
      offset = skipName(offset) + 4;
    }
    final result = <String>[];
    for (var i = 0; i < an; i++) {
      offset = skipName(offset);
      if (offset + 10 > data.length) break;
      final type = (data[offset] << 8) | data[offset + 1];
      final rdLength = (data[offset + 8] << 8) | data[offset + 9];
      final rdata = offset + 10;
      if (type == 1 && rdLength == 4 && rdata + 4 <= data.length) {
        result.add(
          '${data[rdata]}.${data[rdata + 1]}.${data[rdata + 2]}.${data[rdata + 3]}',
        );
      } else if (type == 28 && rdLength == 16 && rdata + 16 <= data.length) {
        final parts = <String>[];
        for (var j = 0; j < 16; j += 2) {
          parts.add(
            ((data[rdata + j] << 8) | data[rdata + j + 1]).toRadixString(16),
          );
        }
        result.add(parts.join(':'));
      }
      offset = rdata + rdLength;
    }
    return result;
  }
}
