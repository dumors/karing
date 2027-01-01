import 'dart:io';

import 'package:crypto/crypto.dart';

/// Hashing helpers.
class CryptoUtils {
  CryptoUtils._();

  /// Lowercase hex SHA-256 of a file, streamed so large downloads do not
  /// need to fit in memory. Returns null when the file cannot be read.
  static Future<String?> getFileSha256(String filePath) async {
    try {
      final file = File(filePath);
      if (!await file.exists()) {
        return null;
      }
      final digest = await sha256.bind(file.openRead()).first;
      return digest.toString();
    } catch (_) {
      return null;
    }
  }
}
