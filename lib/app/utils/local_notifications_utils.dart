import 'dart:async';
import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:karing/app/utils/app_utils.dart';

/// Notification ids/channels for VPN state and traffic state. The id is
/// the notification id (re-posting replaces), the string is the Android
/// channel id.
const int kLocalNotificationsIdVpnStateId = 1;
const String kLocalNotificationsIdVpnState = 'vpn_state';
const int kLocalNotificationsIdNetStateId = 2;
const String kLocalNotificationsIdNetState = 'net_state';

/// Thin wrapper over flutter_local_notifications. All calls are
/// best-effort: notifications are informational and must never break the
/// VPN flow. (Method name `notifiy` is as in the original code.)
class LocalNotifications {
  LocalNotifications._();

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static bool _inited = false;
  static final Map<int, void Function()> _tapCallbacks = {};

  static Future<void> init() async {
    if (_inited) {
      return;
    }
    _inited = true;
    try {
      const android = AndroidInitializationSettings('@mipmap/ic_launcher');
      const darwin = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestSoundPermission: false,
        requestBadgePermission: false,
      );
      const linux = LinuxInitializationSettings(defaultActionName: 'Open');
      final windows = WindowsInitializationSettings(
        appName: AppUtils.getName(),
        appUserModelId: AppUtils.getId(),
        // Fixed GUID identifying this app's notification activator.
        guid: '8f2c1d4e-5a6b-4c7d-9e0f-1a2b3c4d5e6f',
      );
      await _plugin.initialize(
        settings: InitializationSettings(
          android: android,
          iOS: darwin,
          macOS: darwin,
          linux: linux,
          windows: windows,
        ),
        onDidReceiveNotificationResponse: (response) {
          final callback = _tapCallbacks[response.id];
          callback?.call();
        },
      );
    } catch (_) {}
  }

  /// Shows (or replaces) notification [id] on channel [channelId].
  /// [payload] is handed back on tap; [onTap] runs when the user taps it
  /// while the app is alive.
  static Future<void> notifiy(
    int id,
    String channelId,
    String title,
    String body,
    String payload,
    void Function()? onTap,
  ) async {
    await init();
    if (onTap != null) {
      _tapCallbacks[id] = onTap;
    } else {
      _tapCallbacks.remove(id);
    }
    try {
      final details = NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelId,
          importance: Importance.low,
          priority: Priority.low,
          ongoing: true,
          onlyAlertOnce: true,
          showWhen: false,
        ),
        iOS: const DarwinNotificationDetails(
          presentAlert: false,
          presentSound: false,
          presentBadge: false,
        ),
        macOS: const DarwinNotificationDetails(
          presentAlert: false,
          presentSound: false,
          presentBadge: false,
        ),
        linux: const LinuxNotificationDetails(),
        windows: const WindowsNotificationDetails(),
      );
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: details,
        payload: payload,
      );
    } catch (_) {}
  }

  static Future<void> remove(int id) async {
    _tapCallbacks.remove(id);
    try {
      await _plugin.cancel(id: id);
    } catch (_) {}
  }

  static Future<void> removeAll() async {
    _tapCallbacks.clear();
    try {
      await _plugin.cancelAll();
    } catch (_) {}
  }

  /// Whether notifications can be shown at all on this platform.
  static bool support() =>
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.isMacOS ||
      Platform.isWindows ||
      Platform.isLinux;
}
