import 'package:karing/app/runtime/return_result.dart';

/// Cloudflare WARP account data as returned by the WARP registration
/// API. Kept so settings / future registration code have a stable shape
/// to serialize.
class WarpAccount {
  String id = '';
  String token = '';
  String privateKey = '';
  String publicKey = '';
  String peerPublicKey = '';
  String endpoint = '';
  String ipv4 = '';
  String ipv6 = '';
  List<int> reserved = [];
  String license = '';
  String accountType = '';

  bool get isValid => id.isNotEmpty && privateKey.isNotEmpty;

  Map<String, dynamic> toJson() => {
    'id': id,
    'token': token,
    'private_key': privateKey,
    'public_key': publicKey,
    'peer_public_key': peerPublicKey,
    'endpoint': endpoint,
    'ipv4': ipv4,
    'ipv6': ipv6,
    'reserved': reserved,
    'license': license,
    'account_type': accountType,
  };

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) {
      return;
    }
    id = map['id']?.toString() ?? '';
    token = map['token']?.toString() ?? '';
    privateKey = map['private_key']?.toString() ?? '';
    publicKey = map['public_key']?.toString() ?? '';
    peerPublicKey = map['peer_public_key']?.toString() ?? '';
    endpoint = map['endpoint']?.toString() ?? '';
    ipv4 = map['ipv4']?.toString() ?? '';
    ipv6 = map['ipv6']?.toString() ?? '';
    final dynamic reservedValue = map['reserved'];
    reserved = reservedValue is List
        ? reservedValue
              .map((dynamic e) => int.tryParse(e.toString()) ?? 0)
              .toList()
        : [];
    license = map['license']?.toString() ?? '';
    accountType = map['account_type']?.toString() ?? '';
  }
}

/// WARP registration API.
///
/// Registration is deliberately not implemented in this build yet
/// (deferred by decision): the entry points exist so callers compile
/// and fail loudly with a clear error instead of pretending a WARP
/// account was created. No request is sent anywhere.
class CloudflareWarpApi {
  CloudflareWarpApi._();

  /// Length of a WARP+ license key (`xxxxxxxx-xxxxxxxx-xxxxxxxx`).
  static const int licenseLength = 26;

  static const String _kNotImplemented =
      'WARP registration is not implemented in this build yet';

  static Future<ReturnResult<WarpAccount>> register({
    String license = '',
    int? proxyPort,
  }) async {
    return ReturnResult<WarpAccount>(
      error: ReturnResultError(_kNotImplemented, report: false),
    );
  }

  static Future<ReturnResult<WarpAccount>> updateLicense(
    WarpAccount account,
    String license, {
    int? proxyPort,
  }) async {
    return ReturnResult<WarpAccount>(
      error: ReturnResultError(_kNotImplemented, report: false),
    );
  }

  static Future<ReturnResultError?> deleteAccount(
    WarpAccount account, {
    int? proxyPort,
  }) async {
    return ReturnResultError(_kNotImplemented, report: false);
  }
}
