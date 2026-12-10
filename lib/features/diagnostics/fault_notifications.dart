import 'dart:typed_data';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'dtc_presentation.dart';
import '../../l10n/locale_controller.dart';
import '../../l10n/diagnostic_localization.dart';

/// FLAG_INSISTENT asks Android to repeat the alert until the user acknowledges
/// it. Notification permission, device volume and DND remain OS-controlled.
abstract final class FaultNotifications {
  static const alarmId = 4097;
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _initialized = false;
  static Future<void> _initialize() async {
    if (_initialized) return;
    await _plugin.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
    );
    _initialized = true;
  }

  static Future<void> show(
    String title,
    String body, {
    bool severe = false,
  }) async {
    await _initialize();
    title = dtcSummaryTitle(title);
    body = dtcSummaryText(
      body,
      critical: severe || title.startsWith('Critical fault warning'),
    );
    title = CarCareLocale.text(title);
    body = localizedDiagnostic(body);
    await _plugin.show(
      severe ? alarmId : 4098,
      title,
      body,
      NotificationDetails(
        iOS: const DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
        ),
        android: AndroidNotificationDetails(
          severe ? 'carcare_faults_severe' : 'carcare_faults',
          CarCareLocale.text(
            severe ? 'Severe vehicle fault alerts' : 'Vehicle fault alerts',
          ),
          channelDescription: CarCareLocale.text(
            'Measured ECU faults; codes are not a diagnosis.',
          ),
          importance: severe ? Importance.max : Importance.high,
          priority: Priority.high,
          playSound: true,
          enableVibration: true,
          ongoing: severe,
          autoCancel: !severe,
          audioAttributesUsage: severe
              ? AudioAttributesUsage.alarm
              : AudioAttributesUsage.notification,
          additionalFlags: severe ? Int32List.fromList([4]) : null,
          styleInformation: BigTextStyleInformation(body),
        ),
      ),
    );
  }

  static Future<void> cancelAlarm() async {
    await _initialize();
    await _plugin.cancel(alarmId);
  }
}
