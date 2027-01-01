/// Small emoji helpers.
class EmojiUtils {
  EmojiUtils._();

  /// Converts an ISO 3166-1 alpha-2 country code (`US`, `sg`, ...) to its
  /// flag emoji. Returns an empty string for anything that is not exactly
  /// two ASCII letters.
  static String countryCodeToEmoji(String countryCode) {
    final code = countryCode.trim().toUpperCase();
    if (code.length != 2) {
      return '';
    }
    final units = code.codeUnits;
    for (final unit in units) {
      if (unit < 0x41 || unit > 0x5A) {
        return '';
      }
    }
    // Regional indicator symbols start at U+1F1E6 for 'A'.
    return String.fromCharCodes(units.map((unit) => 0x1F1E6 + unit - 0x41));
  }
}
