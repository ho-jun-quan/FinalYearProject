import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import 'package:carcare_mobileapp/features/bookings/supabase_workshop_directory.dart';
import 'package:carcare_mobileapp/features/bookings/bookings.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/health/health_model.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';

import 'support/memory_record_store.dart';
import 'mock_scanner.dart';

const _id = '00000000-0000-4000-8000-000000000001';

class _Directory implements WorkshopDirectory {
  @override
  Future<List<Workshop>> list() async => [
    const Workshop(id: _id, name: 'Real Garage', address: 'Town'),
  ];
  @override
  void close() {}
}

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
  Completer<Map<String, Object?>>? bookingList;
  Map<String, Object?>? booking;
  @override
  Future<Map<String, Object?>> invokeFunction(
    String name,
    String action,
    Map<String, Object?> args, {
    required int ownerId,
  }) async {
    if (action == 'list' && bookingList != null) return bookingList!.future;
    if (action == 'availability') return {'complete': true, 'occupancy': []};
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

// UI scenarios use an injected portal so the process-wide production mutation
// queue does not retain a Future owned by a previous widget test's fake clock.
class _EmergencyPortal implements BookingRepository, PortalBookingRepository {
  _EmergencyPortal(this.store, this.session);
  final MemoryRecordStore store;
  final _Session session;
  @override
  Future<void> save(int ownerId, Booking booking) =>
      LocalBookingRepository(store).save(ownerId, booking);
  @override
  Future<List<Booking>> list(int ownerId, {String? vehicleId}) =>
      LocalBookingRepository(store).list(ownerId, vehicleId: vehicleId);
  @override
  Future<Booking> submit(int ownerId, Booking draft) async {
    final result = await session.invokeFunction('client-bookings', 'submit', {
      'booking': draft.toJson(),
    }, ownerId: ownerId);
    final booking = Booking.fromJson(
      Map<String, Object?>.from(result['booking'] as Map),
    );
    await store.put(ownerId, 'booking', booking.id, booking.toJson());
    return booking;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<AppController> _app(
  _Session session, {
  bool emergencyFake = false,
}) async {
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
    bookingRepository: emergencyFake
        ? _EmergencyPortal(store, session)
        : SupabaseBookingRepository(
            store: store,
            session: session,
            directory: _Directory(),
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
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter.baseflow.com/geolocator'),
          (call) async =>
              call.method == 'isLocationServiceEnabled' ? false : null,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter.baseflow.com/geolocator'),
          null,
        );
  });
  testWidgets('saved appointment history stays visible during a slow refresh', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = _Session();
    final app = await _app(session);
    try {
      final saved = Booking.create(
        vehicleId: 'car',
        scheduledAt: DateTime.now().add(const Duration(days: 1)),
        workshopName: 'Saved Garage',
        customerSnapshot: const {'name': 'Owner'},
        vehicleSnapshot: app.selectedVehicle!.toJson(),
      );
      await app.bookings.save(1, saved);
      await app.bookings.cancel(1, saved.id);
      final failedRefresh = session.bookingList = Completer();
      await tester.pumpWidget(MaterialApp(home: BookingListScreen(app: app)));
      await tester.pump();

      expect(find.text('Saved Garage'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      failedRefresh.completeError(StateError('Portal offline'));
      await tester.pumpAndSettle();
      expect(find.text('Saved Garage'), findsOneWidget);
      expect(find.textContaining('Portal offline'), findsOneWidget);

      final retry = session.bookingList = Completer();
      await tester.tap(find.byTooltip('Refresh'));
      await tester.pump();
      expect(find.text('Saved Garage'), findsOneWidget);
      retry.complete({
        'bookings': [
          {
            ...saved.toJson(),
            'id': 'portal-appointment',
            'remoteId': _id,
            'status': 'completed',
            'workshopName': 'Synced Garage',
          },
        ],
      });
      await tester.pumpAndSettle();
      expect(find.text('Saved Garage'), findsOneWidget);
      expect(find.text('Synced Garage'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    }
  });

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
        await tester.tap(find.text('Select appointment date'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        final slot = find.byType(ListTile).last;
        await tester.ensureVisible(slot);
        await tester.pumpAndSettle();
        await tester.tap(slot);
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
  testWidgets('fault emergency form does not send a second active request', (
    tester,
  ) async {
    final session = _Session();
    final app = await _app(session, emergencyFake: true);
    try {
      final vehicle = app.selectedVehicle!;
      final time = DateTime.utc(2026);
      final active = Booking(
        id: 'active-emergency',
        workshopName: 'Real Garage',
        customerSnapshot: const {},
        vehicleSnapshot: vehicle.toJson(),
        vehicleId: vehicle.id,
        scheduledAt: time,
        createdAt: time,
        updatedAt: time,
        status: BookingStatus.pending,
        emergency: true,
      );
      await app.store.put(
        app.ownerId,
        'booking',
        active.id,
        active.toJson(),
        vehicleId: vehicle.id,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: BookingFormScreen(
            app: app,
            emergency: true,
            triggeredByFault: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Emergency service request'), findsOneWidget);
      final submit = find.widgetWithText(FilledButton, 'Send emergency request');
      final formScroll = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(submit, 300, scrollable: formScroll);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(session.booking, isNull);
      await tester.scrollUntilVisible(
        find.text('An emergency request is already active for this vehicle.'),
        -300,
        scrollable: formScroll,
      );
      expect(find.text('Emergency service request'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
  });

  testWidgets(
    'nearby broadcast submits when location permission is unavailable',
    (tester) async {
      final session = _Session();
      final app = await _app(session, emergencyFake: true);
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
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(session.booking, isNotNull);
        expect(session.booking!['latitude'], isNull);
        expect(session.booking!['longitude'], isNull);
        expect(session.booking!['locationConsent'], isTrue);
        session.submitted.complete({
          'booking': {
            ...session.booking!,
            'remoteId': _id,
            'status': 'pending',
            'revision': 1,
            'dispatchRecipientCount': 1,
          },
        });
        await tester.pumpAndSettle();
        expect(find.text('Emergency request details'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        app.dispose();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
    },
  );
  for (final enable in [false, true]) {
    testWidgets(
      'GPS disabled confirmation synchronizes settings and confirms with toggle $enable',
      (tester) async {
        final session = _Session();
        final app = await _app(session, emergencyFake: true);
        await app.savePreferences(
          app.prefs.copyWith(automaticGpsUpdates: false),
        );
        try {
          await tester.pumpWidget(
            MaterialApp(home: BookingFormScreen(app: app, emergency: true)),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Broadcast to nearby workshops (25 km)'));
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
          expect(find.text('Automatic GPS Updates are off'), findsOneWidget);
          expect(session.booking, isNull);
          await tester.tap(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.widgetWithText(TextButton, 'Cancel'),
            ),
          );
          await tester.pumpAndSettle();
          expect(session.booking, isNull);
          await tester.tap(submit);
          await tester.pumpAndSettle();
          if (enable) {
            await tester.tap(
              find.widgetWithText(SwitchListTile, 'Automatic GPS Updates'),
            );
            await tester.pumpAndSettle();
            expect(app.prefs.automaticGpsUpdates, isTrue);
          }
          await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          for (var frame = 0; frame < 20 && session.booking == null; frame++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          expect(
            session.booking,
            isNotNull,
            reason: tester
                .widgetList<Text>(find.byType(Text))
                .map((w) => w.data)
                .join(' | '),
          );
          expect(app.prefs.automaticGpsUpdates, enable);
          session.submitted.complete({
            'booking': {
              ...session.booking!,
              'remoteId': _id,
              'status': 'pending',
              'revision': 1,
              'dispatchRecipientCount': 1,
            },
          });
          await tester.pumpAndSettle();
          expect(find.text('Emergency request details'), findsOneWidget);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          app.dispose();
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        }
      },
    );
  }
  testWidgets('GPS denial does not resend an emergency draft location', (
    tester,
  ) async {
    final session = _Session();
    final app = await _app(session, emergencyFake: true);
    final draft =
        Booking.create(
          vehicleId: 'car',
          scheduledAt: DateTime.now(),
          workshopName: 'Nearby workshops',
          customerSnapshot: const {'name': 'Owner'},
          vehicleSnapshot: app.selectedVehicle!.toJson(),
          emergency: true,
          workshopMode: WorkshopMode.nearby,
          locationConsent: true,
          latitude: 3,
          longitude: 101,
        ).copyWith(
          locationRecordedAt: DateTime.now().subtract(const Duration(hours: 1)),
        );
    await app.bookings.save(1, draft);
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: BookingFormScreen(app: app, booking: draft),
        ),
      );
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
      for (var frame = 0; frame < 20 && session.booking == null; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(session.booking, isNotNull);
      expect(session.booking!['latitude'], isNull);
      expect(session.booking!['locationRecordedAt'], isNull);
      session.submitted.complete({
        'booking': {
          ...session.booking!,
          'remoteId': _id,
          'status': 'pending',
          'revision': 1,
          'dispatchRecipientCount': 1,
        },
      });
      await tester.pumpAndSettle();
      expect(find.text('Emergency request details'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
  });
}
