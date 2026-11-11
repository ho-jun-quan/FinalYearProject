import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:carcare_mobileapp/app/app_controller.dart';
import 'package:carcare_mobileapp/core/connectivity/internet_monitor.dart';
import 'package:carcare_mobileapp/core/notifications/notification_gateway.dart';
import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/auth/remote_account_session.dart';
import 'package:carcare_mobileapp/features/bookings/booking_screens.dart';
import 'package:carcare_mobileapp/features/bookings/supabase_booking_repository.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/health/health_model.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';

import 'support/memory_record_store.dart';
import 'mock_scanner.dart';

const _id = '00000000-0000-4000-8000-000000000001';

class _Auth implements AuthRepository {
  @override
  Account? get currentUser =>
      const Account(id: 1, name: 'Owner', email: 'owner@example.invalid');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements RemoteAccountSession {
  @override
  int? get currentOwnerId => 1;
  final submitted = Completer<Map<String, Object?>>();
  Map<String, Object?>? booking;
  @override
  Future<Map<String, Object?>> invokeFunction(
    String name,
    String action,
    Map<String, Object?> args, {
    required int ownerId,
  }) async {
    if (action == 'workshops') {
      return {
        'workshops': [
          {'id': _id, 'name': 'Real Garage', 'address': 'Town'},
        ],
      };
    }
    if (action == 'slots') {
      return {
        'slots': [
          {
            'id': _id,
            'workshopId': _id,
            'startsAt': DateTime.now()
                .add(const Duration(days: 1))
                .toIso8601String(),
            'endsAt': DateTime.now()
                .add(const Duration(days: 1, hours: 1))
                .toIso8601String(),
            'available': 1,
          },
        ],
      };
    }
    if (action == 'submit') {
      booking = Map<String, Object?>.from(args['booking'] as Map);
      return submitted.future;
    }
    return {'bookings': []};
  }
}

Future<AppController> _app(_Session session) async {
  final store = MemoryRecordStore();
  final monitor = DiagnosticsMonitor(
    telemetry: TelemetryRepository(store),
    transport: MockScanner({}),
    backgroundWorker: true,
    onAlert: (title, body, {bool severe = false}) async {},
    cancelAlarm: () async {},
  );
  final app = AppController(
    database: LocalDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    ),
    store: store,
    auth: _Auth(),
    internet: InternetMonitor(),
    deviceNotifications: NotificationGateway(),
    monitor: monitor,
    healthModel: const UnconfiguredHealthModel(),
    bookingRepository: SupabaseBookingRepository(
      store: store,
      session: session,
    ),
  );
  await app.vehicles.save(
    1,
    const Vehicle(
      id: 'car',
      ownerId: 1,
      plate: 'AAA1',
      make: 'Proton',
      model: 'Saga',
      year: 2020,
      mileage: 1000,
    ),
  );
  await app.refresh();
  return app;
}

void main() {
  sqfliteFfiInit();
  testWidgets(
    'registered workshop and available slot submit only show received details after acknowledgement',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final session = _Session();
      final app = await _app(session);
      try {
        await tester.pumpWidget(MaterialApp(home: BookingFormScreen(app: app)));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Choose registered workshop'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Real Garage'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Choose available slot'));
        await tester.tap(find.text('Choose available slot'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(ListTile).first);
        await tester.pumpAndSettle();
        final submit = find.widgetWithText(FilledButton, 'Submit appointment');
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        expect(session.booking, isNotNull);
        expect(find.text('Appointment details'), findsNothing);
        session.submitted.complete({
          'booking': {
            ...session.booking!,
            'remoteId': _id,
            'status': 'pending',
            'revision': 1,
            'assignedMechanic': 'Portal mechanic',
            'serviceChecklist': {
              'id': _id,
              'completed': false,
              'tasks': [
                {
                  'id': 'part-check',
                  'description': 'Replace filter',
                  'status': 'Missing Parts',
                  'orderIndex': 0,
                },
              ],
            },
          },
        });
        await tester.pumpAndSettle();
        expect(find.text('Appointment details'), findsOneWidget);
        expect(
          find.textContaining('Received by the workshop portal'),
          findsOneWidget,
        );
        expect(find.text('Assigned mechanic: Portal mechanic'), findsOneWidget);
        expect(find.text('Workshop service progress'), findsOneWidget);
        expect(find.text('Replace filter'), findsOneWidget);
        expect(find.text('Missing Parts'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        app.dispose();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
    },
  );
  testWidgets(
    'nearby broadcast cannot submit without a fresh consented location',
    (tester) async {
      final session = _Session();
      final app = await _app(session);
      try {
        await tester.pumpWidget(
          MaterialApp(home: BookingFormScreen(app: app, emergency: true)),
        );
        await tester.pumpAndSettle();
        final toggle = find.text('Broadcast to nearby workshops (25 km)');
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        final submit = find.widgetWithText(
          FilledButton,
          'Send emergency request',
        );
        await tester.scrollUntilVisible(
          submit,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(submit);
        await tester.pumpAndSettle();
        expect(session.booking, isNull);
        await tester.scrollUntilVisible(
          find.textContaining('Capture a fresh GPS location'),
          -300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          find.textContaining('Capture a fresh GPS location'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        app.dispose();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
    },
  );
}
