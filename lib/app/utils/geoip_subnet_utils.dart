import 'dart:convert';
import 'dart:io';

import 'package:karing/app/utils/log.dart';
import 'package:karing/app/utils/network_utils.dart';
import 'package:path/path.dart' as path;

/// Generates `geoip_subnets.json`: for each country code, one
/// representative IPv4 and IPv6 subnet (used as a fake client subnet
/// for region-locked services). Input files are sing-box geoip rule
/// JSON files named `<country>.json`.
///
/// NOTE (reconstructed file): only referenced from commented-out code
/// in main.dart, so the exact return type is inferred from the asset
/// format: `{country: {"ipv4": cidr, "ipv6": cidr}}`.
class GeoipSubnetUtils {
  GeoipSubnetUtils._();

  static Future<Map<String, Map<String, String>>> genClientSubnet(
    List<String> files,
  ) async {
    final Map<String, Map<String, String>> result = {};
    for (final String filePath in files) {
      final String country = path
          .basenameWithoutExtension(filePath)
          .toLowerCase();
      if (country.length != 2) {
        continue;
      }
      try {
        final String content = await File(filePath).readAsString();
        final dynamic decoded = jsonDecode(content);
        final List<String> cidrs = [];
        void collect(dynamic node) {
          if (node is Map) {
            final dynamic ipCidr = node['ip_cidr'];
            if (ipCidr is List) {
              cidrs.addAll(ipCidr.map((dynamic e) => e.toString()));
            }
            node.values.forEach(collect);
          } else if (node is List) {
            node.forEach(collect);
          }
        }

        collect(decoded);
        String ipv4 = '';
        String ipv6 = '';
        for (final String cidr in cidrs) {
          if (ipv4.isEmpty && NetworkUtils.isIpv4WithMask(cidr)) {
            ipv4 = cidr;
          } else if (ipv6.isEmpty && NetworkUtils.isIpv6WithMask(cidr)) {
            ipv6 = cidr;
          }
          if (ipv4.isNotEmpty && ipv6.isNotEmpty) {
            break;
          }
        }
        if (ipv4.isNotEmpty || ipv6.isNotEmpty) {
          result[country] = {
            if (ipv4.isNotEmpty) 'ipv4': ipv4,
            if (ipv6.isNotEmpty) 'ipv6': ipv6,
          };
        }
      } catch (err) {
        Log.w('GeoipSubnetUtils.genClientSubnet $filePath exception: $err');
      }
    }
    return result;
  }

  static Future<void> saveSubnets(
    Map<String, Map<String, String>> subnets,
    String targetPath,
  ) async {
    final List<String> countries = subnets.keys.toList()..sort();
    final Map<String, Map<String, String>> sorted = {
      for (final String country in countries) country: subnets[country]!,
    };
    final File file = File(targetPath);
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(sorted), flush: true);
  }
}
