import 'dart:typed_data';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Device-local notifications only. No push or email delivery is implied.
class NotificationGateway {
  final FlutterLocalNotificationsPlugin plugin =
      FlutterLocalNotificationsPlugin();
  bool initialized = false;
  Future<void> initialize() async {
    await plugin.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
    );
    initialized = true;
  }

  Future<bool> requestPermission() async =>
      await plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission() ??
      false;
  Future<void> show(String title, String body, {bool severe = false}) async {
    if (!initialized) return;
    await plugin.show(
      severe ? 4097 : DateTime.now().millisecondsSinceEpoch.remainder(1000000),
      title,
      body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          severe ? 'carcare_faults' : 'carcare_updates',
          severe ? 'Critical vehicle faults' : 'CarCare updates',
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
