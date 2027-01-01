/// Defensive conversions from decoded JSON (`dynamic`) to typed values.
/// Config files are user-editable and may come from older versions, so
/// these never throw: anything unusable falls back to the default.
class ConvertUtils {
  ConvertUtils._();

  /// Converts [value] to a list of strings.
  ///
  /// - A [List] is converted element-wise with `toString()` (null elements
  ///   become empty strings).
  /// - A single [String] becomes a one-element list.
  /// - Anything else (including null) returns a copy of [defaultValue].
  ///
  /// When [removeEmpty] is true, empty/whitespace-only entries are dropped
  /// and the rest are trimmed. Pass false when empty entries are
  /// meaningful placeholders (e.g. home screen widget layout).
  static List<String>? getListStringFromDynamic(
    dynamic value,
    bool removeEmpty,
    List<String> defaultValue,
  ) {
    List<String> result;
    if (value is List) {
      result = value.map((e) => e?.toString() ?? '').toList();
    } else if (value is String) {
      result = [value];
    } else {
      return List<String>.of(defaultValue);
    }
    if (removeEmpty) {
      result = result.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    }
    return result;
  }

  static String getStringFromDynamic(dynamic value, String defaultValue) {
    if (value == null) {
      return defaultValue;
    }
    return value.toString();
  }

  static bool getBoolFromDynamic(dynamic value, bool defaultValue) {
    if (value is bool) {
      return value;
    }
    if (value is num) {
      return value != 0;
    }
    if (value is String) {
      final lower = value.toLowerCase();
      if (lower == 'true') {
        return true;
      }
      if (lower == 'false') {
        return false;
      }
    }
    return defaultValue;
  }

  static int getIntFromDynamic(dynamic value, int defaultValue) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value) ?? defaultValue;
    }
    return defaultValue;
  }
}
