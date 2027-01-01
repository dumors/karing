/// Dotted numeric version comparison (`1.2.29.3212` style).
/// Non-numeric segments compare by their leading digits (missing = 0), so
/// `1.2-beta` behaves like `1.2`.
class VersionCompareUtils {
  VersionCompareUtils._();

  static List<int> _parts(String version, int? length) {
    var parts = version.trim().split('.').map((segment) {
      final match = RegExp(r'^\d+').firstMatch(segment.trim());
      return match == null ? 0 : int.parse(match.group(0)!);
    }).toList();
    if (length != null) {
      if (parts.length > length) {
        parts = parts.sublist(0, length);
      }
      while (parts.length < length) {
        parts.add(0);
      }
    }
    return parts;
  }

  static int _compare(List<int> a, List<int> b) {
    final length = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < length; i++) {
      final av = i < a.length ? a[i] : 0;
      final bv = i < b.length ? b[i] : 0;
      if (av != bv) {
        return av < bv ? -1 : 1;
      }
    }
    return 0;
  }

  /// Negative if [a] < [b], 0 if equal, positive if [a] > [b].
  /// Missing trailing segments count as 0 (`1.2` == `1.2.0`).
  static int compareVersion(String a, String b) =>
      _compare(_parts(a, null), _parts(b, null));

  /// Like [compareVersion] but only the first [length] segments of each
  /// version are considered (e.g. core `1.14` vs `1.14.10` with length 2).
  static int compareVersionWithLength(String a, String b, int length) =>
      _compare(_parts(a, length), _parts(b, length));
}
