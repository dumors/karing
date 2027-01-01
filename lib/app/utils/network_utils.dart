import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/log.dart';
import 'package:punycode_converter/punycode_converter.dart';
import 'package:tuple/tuple.dart';

/// One address of one local network interface.
class NetInterfacesInfo {
  String name;
  String address;
  InternetAddressType type;

  NetInterfacesInfo({
    required this.name,
    required this.address,
    required this.type,
  });

  @override
  String toString() => '$name $address';
}

/// Public egress address as seen through the current outbound.
class OutletIpInfo {
  String ip;
  String countryCode;
  String country;

  OutletIpInfo({this.ip = '', this.countryCode = '', this.country = ''});
}

/// Address / interface helpers.
///
/// NOTE (reconstructed file): [getOutletIp] returns
/// `Tuple2<OutletIpInfo?, String?>`; only `item1` (ip / countryCode) is
/// read by callers, so the second element is an error message string.
class NetworkUtils {
  NetworkUtils._();

  // ---------------------------------------------------------- interfaces

  /// Local interface addresses. With [filter] loopback and obvious
  /// virtual adapters (docker bridges, VM host-only, the TUN device
  /// itself) are hidden, which is what the LAN-sync / interface pickers
  /// want. [addressType] restricts to IPv4 or IPv6 when given.
  static Future<List<NetInterfacesInfo>> getInterfaces({
    bool filter = false,
    InternetAddressType? addressType,
  }) async {
    final List<NetInterfacesInfo> result = [];
    try {
      final List<NetworkInterface> interfaces = await NetworkInterface.list(
        includeLoopback: !filter,
        includeLinkLocal: !filter,
        type: addressType ?? InternetAddressType.any,
      );
      for (final NetworkInterface interface in interfaces) {
        if (filter && _isVirtualInterface(interface.name)) {
          continue;
        }
        for (final InternetAddress addr in interface.addresses) {
          if (addressType != null && addr.type != addressType) {
            continue;
          }
          if (filter && (addr.isLoopback || addr.isLinkLocal)) {
            continue;
          }
          result.add(
            NetInterfacesInfo(
              name: interface.name,
              address: addr.address,
              type: addr.type,
            ),
          );
        }
      }
    } catch (err) {
      Log.w('NetworkUtils.getInterfaces exception: $err');
    }
    return result;
  }

  static bool _isVirtualInterface(String name) {
    final String lower = name.toLowerCase();
    const List<String> markers = [
      'docker',
      'veth',
      'vmware',
      'virtualbox',
      'vbox',
      'hyper-v',
      'vethernet',
      'tun',
      'tap',
      'utun',
      'wg',
      'tailscale',
      'zerotier',
      'loopback',
      'lo',
    ];
    for (final String marker in markers) {
      if (lower == marker || lower.startsWith(marker)) {
        return true;
      }
    }
    return false;
  }

  // --------------------------------------------------------------- ports

  /// First bindable port that is not in [ports] (0 when none found).
  /// Spelling follows the original API.
  static Future<int> getAvaliablePort(List<int> ports) async {
    final List<ServerSocket> sockets = [];
    try {
      final int port = await getAvaliablePortNotCloseSocket(ports, sockets);
      return port;
    } finally {
      for (final ServerSocket socket in sockets) {
        await socket.close();
      }
    }
  }

  /// Like [getAvaliablePort] but the probe socket stays open in
  /// [sockets], reserving the port until the caller closes it. This
  /// avoids the race where two services grab the same "free" port.
  static Future<int> getAvaliablePortNotCloseSocket(
    List<int> ports,
    List<ServerSocket> sockets,
  ) async {
    final Random random = Random();
    for (int attempt = 0; attempt < 64; attempt++) {
      // Ephemeral-ish range, away from well-known and proxy defaults.
      final int candidate = 20000 + random.nextInt(40000);
      if (ports.contains(candidate)) {
        continue;
      }
      try {
        final ServerSocket socket = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          candidate,
        );
        sockets.add(socket);
        return candidate;
      } catch (_) {
        continue;
      }
    }
    // Last resort: let the OS pick.
    try {
      final ServerSocket socket = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      if (ports.contains(socket.port)) {
        await socket.close();
        return 0;
      }
      sockets.add(socket);
      return socket.port;
    } catch (_) {
      return 0;
    }
  }

  // ----------------------------------------------------------- validation

  static bool isIpv4(String value) {
    final List<String> parts = value.trim().split('.');
    if (parts.length != 4) {
      return false;
    }
    for (final String part in parts) {
      if (part.isEmpty || part.length > 3) {
        return false;
      }
      final int? n = int.tryParse(part);
      if (n == null || n < 0 || n > 255) {
        return false;
      }
      // Reject leading zeros ("01") which some parsers read as octal.
      if (part.length > 1 && part.startsWith('0')) {
        return false;
      }
    }
    return true;
  }

  static bool isIpv6(String value) {
    String v = value.trim();
    if (v.startsWith('[') && v.endsWith(']')) {
      v = v.substring(1, v.length - 1);
    }
    if (!v.contains(':')) {
      return false;
    }
    final InternetAddress? addr = InternetAddress.tryParse(v);
    return addr != null && addr.type == InternetAddressType.IPv6;
  }

  static bool isIpv4WithMask(String value) {
    final List<String> parts = value.trim().split('/');
    if (parts.length != 2 || !isIpv4(parts[0])) {
      return false;
    }
    final int? mask = int.tryParse(parts[1]);
    return mask != null && mask >= 0 && mask <= 32;
  }

  static bool isIpv6WithMask(String value) {
    final int slash = value.lastIndexOf('/');
    if (slash <= 0) {
      return false;
    }
    if (!isIpv6(value.substring(0, slash))) {
      return false;
    }
    final int? mask = int.tryParse(value.substring(slash + 1));
    return mask != null && mask >= 0 && mask <= 128;
  }

  /// Whether [value] is a syntactically valid domain name. The second
  /// argument is false at every call site; when true a leading `*.`
  /// wildcard label is also accepted.
  static bool isDomain(String value, bool allowWildcard) {
    String domain = value.trim();
    if (domain.isEmpty || domain.length > 253) {
      return false;
    }
    if (allowWildcard && domain.startsWith('*.')) {
      domain = domain.substring(2);
    }
    if (domain.endsWith('.')) {
      domain = domain.substring(0, domain.length - 1);
    }
    if (isIpv4(domain) || isIpv6(domain)) {
      return false;
    }
    final List<String> labels = domain.split('.');
    if (labels.length < 2) {
      return false;
    }
    final RegExp labelPattern = RegExp(
      r'^[\p{L}\p{N}](?:[\p{L}\p{N}-]*[\p{L}\p{N}])?$',
      unicode: true,
    );
    for (final String label in labels) {
      if (label.isEmpty || label.length > 63) {
        return false;
      }
      if (!labelPattern.hasMatch(label)) {
        return false;
      }
    }
    // Top label must not be all numeric (that would be a broken IPv4).
    if (RegExp(r'^\d+$').hasMatch(labels.last)) {
      return false;
    }
    return true;
  }

  /// Punycode form of a (possibly unicode) domain, or null when it
  /// cannot be encoded. ASCII domains are returned unchanged.
  static String? getRealDomain(String domain) {
    final String value = domain.trim();
    if (value.isEmpty) {
      return null;
    }
    if (RegExp(r'^[\x00-\x7F]+$').hasMatch(value)) {
      return value.toLowerCase();
    }
    try {
      final List<String> labels = value.split('.');
      final List<String> encoded = [];
      for (final String label in labels) {
        if (RegExp(r'^[\x00-\x7F]+$').hasMatch(label)) {
          encoded.add(label.toLowerCase());
        } else {
          encoded.add('xn--${Punycode.encode(label.toLowerCase())}');
        }
      }
      return encoded.join('.');
    } catch (_) {
      return null;
    }
  }

  // ----------------------------------------------------------------- dns

  /// Resolve [domain] with the system resolver, preferred family first.
  static Future<List<String>> dnsLookup(String domain, bool preferIpv4) async {
    try {
      final List<InternetAddress> addresses = await InternetAddress.lookup(
        domain,
      ).timeout(const Duration(seconds: 10));
      final List<String> ipv4 = [];
      final List<String> ipv6 = [];
      for (final InternetAddress addr in addresses) {
        if (addr.type == InternetAddressType.IPv4) {
          if (!ipv4.contains(addr.address)) {
            ipv4.add(addr.address);
          }
        } else if (addr.type == InternetAddressType.IPv6) {
          if (!ipv6.contains(addr.address)) {
            ipv6.add(addr.address);
          }
        }
      }
      return preferIpv4 ? [...ipv4, ...ipv6] : [...ipv6, ...ipv4];
    } catch (err) {
      Log.w('NetworkUtils.dnsLookup $domain exception: $err');
      return [];
    }
  }

  // -------------------------------------------------------------- latency

  /// TCP connect latency to [host]:[port] in milliseconds.
  static Future<ReturnResult<int>> testConnectLatency(
    String host,
    int port,
    Duration timeout,
  ) async {
    final Stopwatch watch = Stopwatch()..start();
    Socket? socket;
    try {
      socket = await Socket.connect(host, port, timeout: timeout);
      watch.stop();
      return ReturnResult<int>(data: watch.elapsedMilliseconds);
    } catch (err, stacktrace) {
      return ReturnResult<int>(
        error: ReturnResultError(
          err.toString(),
          report: false,
          stacktrace: stacktrace,
        ),
      );
    } finally {
      socket?.destroy();
    }
  }

  // ------------------------------------------------------------ outlet ip

  /// Public IP / country seen through the local proxy on [proxyPort]
  /// (direct when the port is not usable). Uses Cloudflare's trace
  /// endpoint, which returns both `ip=` and `loc=` in one request and
  /// needs no account.
  static Future<Tuple2<OutletIpInfo?, String?>> getOutletIp(
    int proxyPort,
  ) async {
    final HttpClient client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 10);
    if (proxyPort > 0) {
      client.findProxy = (Uri uri) => 'PROXY 127.0.0.1:$proxyPort';
    } else {
      client.findProxy = (Uri uri) => 'DIRECT';
    }
    try {
      final HttpClientRequest request = await client
          .getUrl(Uri.parse('https://www.cloudflare.com/cdn-cgi/trace'))
          .timeout(const Duration(seconds: 10));
      final HttpClientResponse response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      final String body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != HttpStatus.ok) {
        return Tuple2<OutletIpInfo?, String?>(
          null,
          'http statuscode:${response.statusCode}',
        );
      }
      final OutletIpInfo info = OutletIpInfo();
      for (final String line in body.split('\n')) {
        final int eq = line.indexOf('=');
        if (eq <= 0) {
          continue;
        }
        final String key = line.substring(0, eq).trim();
        final String value = line.substring(eq + 1).trim();
        if (key == 'ip') {
          info.ip = value;
        } else if (key == 'loc') {
          info.countryCode = value;
        }
      }
      if (info.ip.isEmpty) {
        return const Tuple2<OutletIpInfo?, String?>(null, 'ip not found');
      }
      return Tuple2<OutletIpInfo?, String?>(info, null);
    } catch (err) {
      return Tuple2<OutletIpInfo?, String?>(null, err.toString());
    } finally {
      client.close(force: true);
    }
  }
}
