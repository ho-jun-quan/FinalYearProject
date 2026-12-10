import 'dart:typed_data';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../../l10n/locale_controller.dart';
import '../../l10n/diagnostic_localization.dart';

/// Device-local notifications only. No push or email delivery is implied.
class NotificationGateway {
  final FlutterLocalNotificationsPlugin plugin =
      FlutterLocalNotificationsPlugin();
  bool initialized = false;
  Future<void> initialize() async {
    await plugin.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
    );
    initialized = true;
  }

  Future<bool> requestPermission() async {
    final android = plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android != null) {
      return await android.requestNotificationsPermission() ?? false;
    }
    return await plugin
            .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin
            >()
            ?.requestPermissions(alert: true, badge: true, sound: true) ??
        false;
  }

  Future<void> show(String title, String body, {bool severe = false}) async {
    if (!initialized) return;
    title = CarCareLocale.text(title);
    body = localizedDiagnostic(body);
    await plugin.show(
      severe ? 4097 : DateTime.now().millisecondsSinceEpoch.remainder(1000000),
      title,
      body,
      NotificationDetails(
        iOS: const DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
        ),
        android: AndroidNotificationDetails(
          severe ? 'carcare_faults' : 'carcare_updates',
          CarCareLocale.text(
            severe ? 'Critical vehicle faults' : 'CarCare updates',
          ),
          importance: severe ? Importance.max : Importance.high,
          priority: Priority.high,
          ongoing: severe,
          autoCancel: !severe,
          additionalFlags: severe ? Int32List.fromList([4]) : null,
          styleInformation: BigTextStyleInformation(body),
        ),
      ),
    );
  }

  Future<void> acknowledgeFault() => plugin.cancel(4097);
}
