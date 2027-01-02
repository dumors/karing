// Sustained-bandwidth probe: download a LARGE fixed file through
// the exit and time it. Real-device root cause (2027-01-02): the
// old probe fetched the service homepage — PornHub/Eporner homepages
// are ~42KB, so every probe "failed (只下载到 42KB)" and no Mbps was
// ever produced. A homepage is not a bandwidth measurement.
//
// Targets are tried in order until one yields enough bytes; a small
// or dead target falls through to the next instead of failing the
// whole probe. Bytes from a too-small target do not count toward
// the result (they would flatter a slow exit).
import 'dart:async';
import 'dart:io';

/// Large-file download targets, fastest/most reliable first.
/// Cloudflare's speed endpoint serves an exact byte count; the
/// others are public fixed-size test files. The service homepage is
/// deliberately NOT a target.
const List<String> kBandwidthProbeUrls = [
  'https://speed.cloudflare.com/__down?bytes=10000000',
  'https://proof.ovh.net/files/10Mb.dat',
  'https://download.thinkbroadband.com/10MB.zip',
];

class BandwidthProbeResult {
  final double? mbps;
  final int bytes;
  final String? error;
  final String? usedUrl;

  const BandwidthProbeResult({
    this.mbps,
    this.bytes = 0,
    this.error,
    this.usedUrl,
  });

  bool get ok => mbps != null;
}

/// Minimum bytes for a measurement to count as sustained bandwidth.
const int kBandwidthMinBytes = 512 * 1024;

/// Download from [urls] in order through [proxyPort] (mixed inbound;
/// null = direct, used by local tests) until [capBytes] or
/// [timeout] per target. Returns sustained Mbps timed from first
/// byte. A target that errors, returns HTTP >=400, or yields fewer
/// than [minBytes] is abandoned for the next target.
Future<BandwidthProbeResult> measureBandwidth({
  List<String> urls = kBandwidthProbeUrls,
  int? proxyPort,
  int capBytes = 4 * 1024 * 1024,
  int minBytes = kBandwidthMinBytes,
  Duration timeout = const Duration(seconds: 10),
  HttpClient Function()? clientFactory,
}) async {
  Object? lastError;
  var bestBytes = 0;
  for (final url in urls) {
    final client =
        clientFactory?.call() ??
        (HttpClient()
          ..connectionTimeout = const Duration(seconds: 4)
          ..autoUncompress = false);
    if (proxyPort != null) {
      client.findProxy = (uri) => 'PROXY 127.0.0.1:$proxyPort';
    }
    var bytes = 0;
    DateTime? firstByteAt;
    final deadline = DateTime.now().add(timeout);
    try {
      final request = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 4));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android 14) EasyLink/0.0.1',
      );
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      // Ask for a bounded slice where the server supports Range;
      // servers that ignore it are stopped at capBytes anyway.
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${capBytes - 1}');
      final response = await request.close().timeout(
        const Duration(seconds: 4),
      );
      if (response.statusCode >= 400) {
        lastError = 'HTTP ${response.statusCode}';
        await response.drain<void>().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        continue;
      }
      await for (final chunk in response.timeout(const Duration(seconds: 3))) {
        firstByteAt ??= DateTime.now();
        bytes += chunk.length;
        if (bytes >= capBytes) break;
        if (DateTime.now().isAfter(deadline)) break;
      }
    } catch (e) {
      lastError = e;
    } finally {
      client.close(force: true);
    }
    if (bytes > bestBytes) bestBytes = bytes;
    if (bytes >= minBytes && firstByteAt != null) {
      var seconds =
          DateTime.now().difference(firstByteAt).inMilliseconds / 1000;
      if (seconds < 0.2) seconds = 0.2;
      return BandwidthProbeResult(
        mbps: bytes * 8 / seconds / 1e6,
        bytes: bytes,
        usedUrl: url,
      );
    }
    // Too small (e.g. a 42KB homepage / error page): not a
    // measurement — try the next target.
    lastError ??= '只下载到 ${bytes ~/ 1024}KB';
  }
  return BandwidthProbeResult(
    bytes: bestBytes,
    error: lastError?.toString() ?? '全部测速目标失败',
  );
}
