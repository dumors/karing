/// Stack trace formatting for error dialogs and logs.
class StackTraceUtils {
  StackTraceUtils._();

  /// Trims [stackTrace] to the first [maxLines] frames so it fits in a
  /// dialog. Returns an empty string for a null trace.
  static String trim(StackTrace? stackTrace, {int maxLines = 20}) {
    if (stackTrace == null) {
      return '';
    }
    final lines = stackTrace
        .toString()
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .toList();
    if (lines.length <= maxLines) {
      return lines.join('\n');
    }
    return '${lines.sublist(0, maxLines).join('\n')}\n...';
  }
}
