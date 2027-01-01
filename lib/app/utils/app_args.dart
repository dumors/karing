/// Command line arguments understood by the app itself.
///
/// [launchStartup] is passed by the launch-at-startup registration so the
/// app knows it was started by the system (and should stay in the
/// background) rather than by the user. Whoever registers the startup
/// entry must pass exactly this string.
class AppArgs {
  AppArgs._();

  static const String launchStartup = '--launch-startup';
}
