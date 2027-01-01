import 'package:flutter/services.dart';
import 'package:karing/app/utils/log.dart';

/// Built-in rule-set code lists shipped as assets (geosite / geoip /
/// ACL codes), used to validate and autocomplete rule-set names.
class RulesetCodesUtils {
  RulesetCodesUtils._();

  static List<String>? _siteCodes;
  static List<String>? _ipCodes;
  static List<String>? _aclCodes;

  static Future<List<String>> _load(String asset) async {
    try {
      final String content = await rootBundle.loadString(asset);
      return content
          .split('\n')
          .map((String e) => e.trim())
          .where((String e) => e.isNotEmpty)
          .toList();
    } catch (err) {
      Log.w('RulesetCodesUtils load $asset exception: $err');
      return [];
    }
  }

  static Future<List<String>> siteCodes() async {
    _siteCodes ??= await _load('assets/datas/geosite_codes.txt');
    return _siteCodes!;
  }

  static Future<List<String>> ipCodes() async {
    _ipCodes ??= await _load('assets/datas/geoip_codes.txt');
    return _ipCodes!;
  }

  static Future<List<String>> aclCodes() async {
    _aclCodes ??= await _load('assets/datas/acl_codes.txt');
    return _aclCodes!;
  }

  static Future<Set<int>> siteCodesHashCode() async {
    return (await siteCodes()).map((String e) => e.hashCode).toSet();
  }

  static Future<Set<int>> ipCodesHashCode() async {
    return (await ipCodes()).map((String e) => e.hashCode).toSet();
  }

  static Future<Set<int>> aclCodesHashCode() async {
    return (await aclCodes()).map((String e) => e.hashCode).toSet();
  }
}
