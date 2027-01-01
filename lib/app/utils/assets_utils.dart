import 'package:flutter/services.dart';

/// Bundled asset loading.
class AssetsUtils {
  AssetsUtils._();

  /// The user agreement text shipped in `assets/txts/`, Chinese when
  /// [isChinese], English otherwise. Returns an empty string if the asset
  /// cannot be loaded.
  static Future<String> loadUserAgreement(bool isChinese) async {
    final asset = isChinese
        ? 'assets/txts/user_agreement_cn.txt'
        : 'assets/txts/user_agreement_en.txt';
    try {
      return await rootBundle.loadString(asset);
    } catch (_) {
      return '';
    }
  }
}
