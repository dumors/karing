/// Outcome of the Linux single-instance check.
class LinuxSingleInstanceResult {
  const LinuxSingleInstanceResult({required this.isFirst, this.error});

  /// True when this process should keep running.
  final bool isFirst;

  /// Set when another instance exists but could not be focused / handed
  /// the command line arguments.
  final Object? error;
}

/// Linux single-instance arbitration on top of flutter_single_instance.
///
/// The plugin can transiently report "not first" (stale lock, session bus
/// hiccup), and quitting on that report makes the app silently fail to
/// launch. So: retry the check on exceptions, and if the check itself
/// keeps failing, assume this is the first instance and continue. When
/// another instance really exists, hand it the arguments via [focus];
/// only if that also fails (and the other instance is still there) is an
/// error reported, so the caller can exit non-zero instead of starting a
/// duplicate that would fight over ports and the profile directory.
Future<LinuxSingleInstanceResult> checkLinuxSingleInstance({
  required Future<bool> Function() isFirstInstance,
  required Future<void> Function() focus,
  required bool hasArguments,
}) async {
  bool? first;
  for (var attempt = 0; attempt < 3; attempt++) {
    try {
      first = await isFirstInstance();
      break;
    } catch (_) {
      if (attempt < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
  }
  if (first == null) {
    // The check itself is broken; do not block the launch on it.
    return const LinuxSingleInstanceResult(isFirst: true);
  }
  if (first) {
    return const LinuxSingleInstanceResult(isFirst: true);
  }

  try {
    await focus();
    return const LinuxSingleInstanceResult(isFirst: false);
  } catch (err) {
    // The other instance may have exited between the check and the focus
    // attempt; if so, this process becomes the first instance.
    try {
      if (await isFirstInstance()) {
        return const LinuxSingleInstanceResult(isFirst: true);
      }
    } catch (_) {}
    return LinuxSingleInstanceResult(isFirst: false, error: err);
  }
}
