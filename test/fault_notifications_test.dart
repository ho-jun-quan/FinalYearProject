import 'package:carcare_mobileapp/features/diagnostics/fault_notifications.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('critical alerts use one insistent ongoing Android notification until explicit cancellation', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'initialize' ? true : null;
    });
    try {
      await FaultNotifications.show(
        'Critical vehicle fault',
        'Air & fuel. Stop immediately when safe.',
        severe: true,
      );
      await FaultNotifications.show(
        'Critical vehicle fault',
        'Air & fuel, Computer. Stop immediately when safe.',
        severe: true,
      );
      await FaultNotifications.show(
        'Vehicle fault reported',
        'P1999 · Unknown\nSeverity: Undetermined\nDriving recommendation: Unknown fault: severity and driving safety are undetermined.\nStatus: pending\nSource: Legacy',
      );
      final shows = calls
          .where((c) => c.method == 'show')
          .map((c) => c.arguments as Map)
          .toList();
      expect(shows.map((s) => s['id']), [
        FaultNotifications.alarmId,
        FaultNotifications.alarmId,
        4098,
      ]);
      for (final show in shows.take(2)) {
        final settings = (show['platformSpecifics'] as Map);
        expect(settings['additionalFlags'], [4]);
        expect(settings['ongoing'], isTrue);
        expect(settings['autoCancel'], isFalse);
        expect(settings['playSound'], isTrue);
      }
      expect(
        (shows.last['platformSpecifics'] as Map)['additionalFlags'],
        isNull,
      );
      expect(shows.last['body'], contains('P1999'));
      expect(shows.last['body'], contains('Unknown fault:'));
      expect(shows.last['body'], isNot(contains('Driving recommendation:')));
      expect(shows.last['body'], isNot(contains('Status:')));
      expect(shows.last['body'], isNot(contains('Source:')));
      expect(shows.first['body'], 'Air & fuel. Stop immediately when safe.');
      expect(calls.where((c) => c.method == 'cancel'), isEmpty);
      await FaultNotifications.cancelAlarm();
      expect((calls.last.arguments as Map)['id'], FaultNotifications.alarmId);
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
