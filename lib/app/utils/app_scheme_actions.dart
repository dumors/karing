/// Names used in `karing://` deep links and in the LAN-sync / tvOS HTTP
/// endpoints.
///
/// The deep-link actions are fixed by the scheme handler comments
/// (`karing://connect?background=false`, `karing://install-config?...`,
/// `karing://restore-backup?...`, `karing://tvos?ips=...`).
///
/// NOTE (reconstructed file): the sync / tvOS action strings are only
/// ever compared against values this same build produced (QR code host,
/// local HTTP route), so they are self-consistent by construction. If
/// interop with the official tvOS build is ever needed, the tvOS values
/// must be matched to that build's strings.
class AppSchemeActions {
  AppSchemeActions._();

  static String scheme() => 'easylink';

  static String connectAction() => 'connect';

  static String disconnectAction() => 'disconnect';

  static String reconnectAction() => 'reconnect';

  static String installConfigAction() => 'install-config';

  static String restoreBackup() => 'restore-backup';

  /// LAN sync: QR host + HTTP route for "push my backup to you".
  static String syncUploadAction() => 'sync-upload';

  /// LAN sync: QR host + HTTP route for "pull my backup from me".
  static String syncDownloadAction() => 'sync-download';

  /// Host part of the Apple TV pairing link (`karing://tvos?...`).
  static String appleTVHost() => 'tvos';

  static String appleTVGetFileContentAction() => 'get-file-content';

  static String appleTVSyncUploadAction() => 'sync-upload';

  static String appleTVDeleteCoreConfigAction() => 'delete-core-config';
}
