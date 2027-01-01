/// Sentry initialisation.
///
/// Deliberately disabled in this build (cut by decision): Sentry is
/// not initialised and nothing is sent anywhere. The signature stays
/// so main() compiles unchanged.
///
/// NOTE: this directory is gitignored upstream (`/lib/app/private`);
/// the fork needs that rule removed or this file force-added.
class SentryUtilsPrivate {
  SentryUtilsPrivate._();

  static Future<void> init(int maxDays) async {}
}
