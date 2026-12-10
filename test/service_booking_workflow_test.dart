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
import 'package:carcare_mobileapp/features/bookings/service_request_checklist.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance_screens.dart';
import 'package:carcare_mobileapp/features/maintenance/derived_maintenance.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/health/health_model.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:carcare_mobileapp/obd/obd_session.dart';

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
  bool autoAck = true;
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
      return autoAck
          ? {
              'booking': {
                ...booking!,
                'remoteId': _id,
                'status': 'pending',
                'revision': 1,
              },
            }
          : submitted.future;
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
  Future<List<Workshop>> workshops(
    int ownerId, {
    double? latitude,
    double? longitude,
    double? radiusKm,
  }) async => [const Workshop(id: _id, name: 'Real Garage', address: 'Town')];
  @override
  Future<List<WorkshopSlot>> availableSlots(
    int ownerId,
    String workshopId, {
    DateTime? from,
  }) async => [
    WorkshopSlot(
      id: _id,
      workshopId: _id,
      startsAt: DateTime.now().add(const Duration(days: 1)),
      endsAt: DateTime.now().add(const Duration(days: 1, hours: 1)),
      available: 2,
    ),
  ];
  @override
  Future<Booking> updateBooking(int ownerId, Booking booking) async {
    session.booking = booking.toJson();
    await store.put(ownerId, 'booking', booking.id, booking.toJson());
    return booking;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FaultUnavailableStore extends MemoryRecordStore {
  bool unavailable = false;
  @override
  Future<List<Map<String, Object?>>> list(
    int ownerId,
    String kind, {
    String? vehicleId,
  }) {
    if (unavailable && kind == 'dtc') {
      throw StateError('Diagnostic cache unavailable');
    }
    return super.list(ownerId, kind, vehicleId: vehicleId);
  }
}

final _apps = <AppController>[];

Future<AppController> _app(
  _Session session, {
  bool emergencyFake = true,
  bool local = false,
  MemoryRecordStore? storeOverride,
}) async {
  final store = storeOverride ?? MemoryRecordStore();
  final monitor = DiagnosticsMonitor(
    telemetry: TelemetryRepository(store),
    transport: MockScanner(initialization()),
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
    bookingRepository: local
        ? LocalBookingRepository(store)
        : emergencyFake
        ? _EmergencyPortal(store, session)
        : SupabaseBookingRepository(
            store: store,
            session: session,
            directory: _Directory(),
          ),
  );
  _apps.add(app);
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
      scannerAddress: 'mock',
    ),
  );
  await app.refresh();
  return app;
}

Finder field(String label) => find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.labelText == label,
);

Future<void> tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<MaintenanceInterval> addInterval(
  AppController app,
  String name,
  int km, {
  String vehicleId = 'car',
}) async {
  final interval = MaintenanceInterval.create(
    vehicleId: vehicleId,
    name: name,
    kmInterval: km,
    daysInterval: 0,
    baselineMileage: 0,
    baselineDate: DateTime.now().subtract(const Duration(days: 1)),
  );
  await app.maintenance.save(1, interval);
  return interval;
}

Future<void> showForm(
  WidgetTester tester,
  AppController app, {
  Booking? booking,
  bool emergency = false,
}) async {
  tester.view.physicalSize = const Size(900, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: BookingFormScreen(app: app, booking: booking, emergency: emergency),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> chooseReservation(WidgetTester tester) async {
  await tap(tester, find.text('Choose registered workshop'));
  await tap(tester, find.text('Real Garage'));
  await tap(tester, find.text('Choose available slot'));
  await tap(tester, find.text('Select appointment date'));
  await tap(tester, find.text('OK'));
  await tap(tester, find.byType(ListTile).last);
}

void _widgetTest(String description, Future<void> Function(WidgetTester) body) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      for (final app in _apps) {
        app.dispose();
      }
      _apps.clear();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
  });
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

  test(
    'request notes omit empty sections and retain a labelled newline list',
    () {
      expect(serviceRequestNotes({}, '  '), '');
      expect(serviceRequestNotes({}, '  Check brakes  '), 'Check brakes');
      expect(
        serviceRequestNotes({'a': 'Oil', 'b': 'Filter'}, ''),
        'Selected maintenance items:\n- Oil\n- Filter',
      );
      expect(
        serviceRequestNotes({'a': 'Oil'}, '  Noise\non turning  '),
        'Selected maintenance items:\n- Oil\n\nNoise\non turning',
      );
    },
  );

  _widgetTest(
    'selection, deselection, draft reopening and vehicle switching keep notes separate',
    (tester) async {
      final app = await _app(_Session());
      final oil = await addInterval(app, 'Engine oil', 500);
      await addInterval(app, 'Air filter', 1100);
      await addInterval(app, 'Inspection', 10000);
      await app.vehicles.save(
        1,
        const Vehicle(
          id: 'second',
          ownerId: 1,
          plate: 'BBB2',
          make: 'Proton',
          model: 'Saga',
          year: 2020,
          mileage: 100,
        ),
      );
      await addInterval(app, 'Second car tyres', 5000, vehicleId: 'second');
      await app.refresh();
      app.derivedMaintenance = [
        DerivedMaintenanceItem(
          id: 'dtc:P0301',
          name: 'Fault inspection',
          detail: '',
          displayValue: 'P0301',
          recordedAt: DateTime.now(),
          source: DerivedMaintenanceSource.dtc,
        ),
      ];
      await showForm(tester, app);
      expect(find.text('Fault inspection'), findsNothing);
      expect(find.text('Overdue'), findsOneWidget);
      expect(find.text('Upcoming'), findsOneWidget);
      expect(
        tester
            .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
            .every((w) => w.value == false),
        isTrue,
      );
      await tap(tester, find.byKey(ValueKey('service-item-${oil.id}')));
      await tester.enterText(field('Notes (optional)'), 'Listen for noise');
      await tap(tester, find.text('Save local draft'));
      final saved = (await app.bookings.list(1)).single;
      expect(saved.selectedMaintenanceItems, {oil.id: 'Engine oil'});
      expect(
        saved.notes,
        'Selected maintenance items:\n- Engine oil\n\nListen for noise',
      );
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: BookingFormScreen(app: app, booking: saved),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(field('Notes (optional)')).controller!.text,
        'Listen for noise',
      );
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(ValueKey('service-item-${oil.id}')),
            )
            .value,
        isTrue,
      );
      await tap(tester, find.byKey(ValueKey('service-item-${oil.id}')));
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(ValueKey('service-item-${oil.id}')),
            )
            .value,
        isFalse,
      );
      await tap(tester, find.byKey(ValueKey('service-item-${oil.id}')));
      await app.selectVehicle('second');
      await tester.pumpAndSettle();
      expect(find.text('Engine oil'), findsNothing);
      expect(find.text('Second car tyres'), findsOneWidget);
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      await tap(tester, find.text('Save local draft'));
      final second = (await app.bookings.list(1, vehicleId: 'second')).single;
      expect(second.selectedMaintenanceItems, isEmpty);
      expect(second.notes, 'Listen for noise');
    },
  );

  _widgetTest('empty checklist and notes submit with unavailable telemetry', (
    tester,
  ) async {
    final session = _Session();
    final app = await _app(session);
    await showForm(tester, app);
    expect(
      find.text('No maintenance items configured for this vehicle.'),
      findsOneWidget,
    );
    final notice = find.text(
      'DTCs and live vehicle readings are automatically shared with the workshop.',
    );
    expect(
      tester.getTopLeft(notice).dy,
      greaterThan(tester.getTopLeft(field('Notes (optional)')).dy),
    );
    expect(
      tester.getTopLeft(notice).dy,
      lessThan(tester.getTopLeft(find.text('Submit appointment')).dy),
    );
    await chooseReservation(tester);
    await tap(tester, find.text('Submit appointment'));
    expect(session.booking!['notes'], '');
    expect(session.booking!['dtcCodes'], isEmpty);
    expect((session.booking!['telemetrySnapshot'] as Map)['samples'], isEmpty);
    expect(find.text('Appointment details'), findsOneWidget);
  });

  _widgetTest(
    'selected items and fresh DTCs submit without resetting intervals',
    (tester) async {
      final session = _Session();
      final app = await _app(session);
      final oil = await addInterval(app, 'Oil', 500);
      await app.telemetry.saveDtcs(1, 'car', ['P0301'], DateTime.now());
      await app.refresh();
      await showForm(tester, app);
      await tap(tester, find.byKey(ValueKey('service-item-${oil.id}')));
      await chooseReservation(tester);
      await tap(tester, find.text('Submit appointment'));
      expect(session.booking!['notes'], 'Selected maintenance items:\n- Oil');
      expect(session.booking!['dtcCodes'], ['P0301']);
      expect((await app.maintenance.list(1, 'car')).single.baselineMileage, 0);
      expect(await app.maintenance.history(1, 'car'), isEmpty);
    },
  );

  _widgetTest(
    'appointment amendments lock service and notes and omit the checklist',
    (tester) async {
      final session = _Session();
      final app = await _app(session);
      await addInterval(app, 'Oil', 500);
      await app.refresh();
      final original = Booking.create(
        vehicleId: 'car',
        scheduledAt: DateTime.now().add(const Duration(days: 1)),
        workshopName: 'Real Garage',
        customerSnapshot: {'name': 'Original'},
        vehicleSnapshot: app.selectedVehicle!.toJson(),
        notes: 'Original request',
        dtcCodes: ['P0301'],
      );
      final booking = Booking.fromJson({
        ...original.toJson(),
        'remoteId': _id,
        'workshopId': _id,
        'slotId': _id,
        'revision': 1,
        'status': 'approved',
      });
      await showForm(tester, app, booking: booking);
      expect(find.byType(ServiceRequestChecklist), findsNothing);
      expect(
        tester.widget<TextField>(field('Notes (optional)')).enabled,
        isFalse,
      );
      expect(
        tester.widget<TextField>(field('Requested service')).enabled,
        isFalse,
      );
      await tap(tester, find.text('Submit changes for approval'));
      expect(session.booking!['notes'], 'Original request');
      expect(session.booking!['dtcCodes'], ['P0301']);
      expect(session.booking!['customerSnapshot'], {'name': 'Original'});
      expect(booking.cancellable, isTrue);
    },
  );

  _widgetTest(
    'local draft preserves selections across editing and emergency has no checklist',
    (tester) async {
      final app = await _app(_Session(), local: true);
      final oil = await addInterval(app, 'Oil', 500);
      await app.refresh();
      await showForm(tester, app);
      await tester.enterText(field('Workshop name'), 'Garage');
      await tap(tester, find.byKey(ValueKey('service-item-${oil.id}')));
      await tap(tester, find.text('Save local draft'));
      final saved = (await app.bookings.list(1)).single;
      expect(saved.notes, 'Selected maintenance items:\n- Oil');
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: BookingFormScreen(app: app, booking: saved),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(field('Notes (optional)')).controller!.text,
        isEmpty,
      );
      await tap(tester, find.text('Save local draft'));
      expect((await app.bookings.list(1)).single.notes, saved.notes);
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: BookingFormScreen(app: app, emergency: true),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ServiceRequestChecklist), findsNothing);
    },
  );

  _widgetTest(
    'interval cards retain manual resets and general booking entry points',
    (tester) async {
      final app = await _app(_Session());
      await addInterval(app, 'Oil', 500);
      await app.refresh();
      await showForm(tester, app);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: MaintenanceView(app: app)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Book Service'), findsNothing);
      expect(find.text('Reset After Service'), findsOneWidget);
      expect(find.text('Create service appointment'), findsOneWidget);
      expect(find.text('View service appointments'), findsOneWidget);
      final oil = app.intervals.single;
      await app.maintenance.reset(1, oil, mileage: 1000);
      expect(
        (await app.maintenance.list(1, 'car')).single.baselineMileage,
        1000,
      );
      expect((await app.maintenance.history(1, 'car')).length, 1);
      expect(await app.bookings.list(1), isEmpty);
    },
  );
  _widgetTest(
    'live attachments include only valid fresh readings and unavailable fault storage is optional',
    (tester) async {
      final store = _FaultUnavailableStore();
      final app = await _app(_Session(), storeOverride: store);
      await showForm(tester, app);
      await tester.runAsync(() => app.diagnostics.connectSaved());
      final scanner = app.diagnostics.controller;
      expect(scanner.ecuVerified, isTrue);
      final now = DateTime.now();
      scanner.rpm = ObdReading(800, 'rpm', now);
      scanner.speed = ObdReading(double.nan, 'km/h', now);
      scanner.fuel = ObdReading(
        50,
        '%',
        now.subtract(const Duration(minutes: 1)),
      );
      await store.put(
        1,
        'dtc',
        'legacy-fault',
        FaultSnapshot(
          id: 'legacy-fault',
          vehicleId: 'car',
          codes: ['P0301', 'P0000', 'invalid'],
          timestamp: now,
        ).toMap(),
        vehicleId: 'car',
      );
      final captured = await app.captureBookingDiagnostics(1, 'car');
      expect(captured['dtcCodes'], ['P0301']);
      final samples = (captured['telemetrySnapshot'] as Map)['samples'] as List;
      expect(samples.map((s) => (s as Map)['metric']), ['rpm']);
      store.unavailable = true;
      final unavailable = await app.captureBookingDiagnostics(1, 'car');
      expect(unavailable['dtcCodes'], isEmpty);
      expect(
        ((unavailable['telemetrySnapshot'] as Map)['samples'] as List).length,
        1,
      );
    },
  );
}
