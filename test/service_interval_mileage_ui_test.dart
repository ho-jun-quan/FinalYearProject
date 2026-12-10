import 'package:carcare_mobileapp/app/app_controller.dart';
import 'package:carcare_mobileapp/core/connectivity/internet_monitor.dart';
import 'package:carcare_mobileapp/core/notifications/notification_gateway.dart';
import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/maintenance/derived_maintenance.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance_screens.dart';
import 'package:carcare_mobileapp/features/settings/preferences.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'mock_scanner.dart';
import 'support/memory_record_store.dart';

const _account = Account(id: 1, name: 'Owner', email: 'owner@example.com');
const _vehicle = Vehicle(
  id: 'car',
  ownerId: 1,
  plate: 'WXY1234',
  make: 'Proton',
  model: 'Saga',
  year: 2020,
  mileage: 12000,
  mileageFractionKm: .75,
  mileageEstimated: true,
);

class _TestAuth implements AuthRepository {
  @override
  Account? currentUser = _account;
  @override
  Future<Account> register({
    required String name,
    required String email,
    required String password,
  }) async => _account;
  @override
  Future<Account> login(
    String email,
    String password, {
    required bool rememberMe,
  }) async => currentUser = _account;
  @override
  Future<Account?> restoreSession() async => currentUser;
  @override
  Future<void> logout() async {
    currentUser = null;
  }

  @override
  Future<Account> updateProfile({
    required String name,
    required String email,
  }) async => currentUser = Account(id: 1, name: name, email: email);
  @override
  Future<void> changePassword(String newPassword) async {}
  @override
  Future<void> deleteAccount() async {
    currentUser = null;
  }
}

final _activeControllers = <AppController>[];

Future<AppController> _fixture({bool intervals = false}) async {
  final store = MemoryRecordStore();
  final monitor = DiagnosticsMonitor(
    telemetry: TelemetryRepository(store),
    onAlert: (title, body, {bool severe = false}) async {},
    transport: MockScanner({}),
    backgroundWorker: true,
    cancelAlarm: () async {},
  );
  final app = AppController(
    database: LocalDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    ),
    store: store,
    auth: _TestAuth(),
    internet: InternetMonitor(),
    deviceNotifications: NotificationGateway(),
    monitor: monitor,
  );
  _activeControllers.add(app);
  // Exercise real repositories and refreshes without native notification APIs.
  app.prefs = const AppPreferences(notifications: false);
  await app.vehicles.save(1, _vehicle);
  if (intervals) {
    for (final (name, km) in [('Engine oil', 5000), ('ATF oil', 10000)]) {
      await app.maintenance.save(
        1,
        MaintenanceInterval.create(
          vehicleId: _vehicle.id,
          name: name,
          kmInterval: km,
          daysInterval: 0,
          baselineMileage: 10000,
          baselineDate: DateTime.now().subtract(const Duration(days: 1)),
        ),
      );
    }
  }
  await app.refresh();
  return app;
}

void _widgetTest(String description, Future<void> Function(WidgetTester) body) {
  testWidgets(description, (tester) async {
    tester.view.physicalSize = const Size(430, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      for (final app in _activeControllers) {
        app.dispose();
      }
      _activeControllers.clear();
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
      });
    }
  });
}

Future<void> _showMaintenance(WidgetTester tester, AppController app) async {
  await tester.pumpWidget(
    MaterialApp(
      home: ListenableBuilder(
        listenable: app,
        builder: (context, _) => Scaffold(body: MaintenanceView(app: app)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, String label, String value) async {
  final target = _field(label);
  await tester.ensureVisible(target);
  await tester.enterText(target, value);
}

void main() {
  sqfliteFfiInit();

  _widgetTest('maintenance cards and editor show full last service dates', (
    tester,
  ) async {
    final app = await _fixture();
    final interval = MaintenanceInterval.create(
      vehicleId: _vehicle.id,
      name: 'Engine oil',
      kmInterval: 5000,
      daysInterval: 0,
      baselineMileage: 10000,
      baselineDate: DateTime(2024, 2, 9),
    );
    await app.maintenance.save(_account.id, interval);
    await app.refresh();
    app.derivedMaintenance = [
      DerivedMaintenanceItem(
        id: 'pid:oilLife',
        name: 'Engine oil service',
        detail: '',
        displayValue: '0 %',
        recordedAt: DateTime(2024, 2, 10, 14, 30),
        source: DerivedMaintenanceSource.pid,
        lastService: ServiceRecord(
          id: 'service',
          vehicleId: _vehicle.id,
          intervalId: 'pid:oilLife',
          name: 'Engine oil service',
          mileage: 9000,
          performedAt: DateTime(2024, 1, 8),
        ),
      ),
    ];
    await _showMaintenance(tester, app);
    expect(
      find.text('Last service: 10000 km · 09 - Feb - 2024'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Last service: 9000 km · 08 - Jan - 2024'),
      findsOneWidget,
    );

    await _tap(tester, 'Configure');
    expect(find.text('09 - Feb - 2024'), findsOneWidget);
    await _tap(tester, 'Last service date');
    await _tap(tester, '15');
    await _tap(tester, 'OK');
    expect(find.text('15 - Feb - 2024'), findsOneWidget);
    await _tap(tester, 'Save interval');
    expect(
      find.text('Last service: 10000 km · 15 - Feb - 2024'),
      findsOneWidget,
    );
  });

  _widgetTest('interval forms create, edit, and clear optional remarks', (
    tester,
  ) async {
    final app = await _fixture();
    await _showMaintenance(tester, app);
    await _tap(tester, 'Configure maintenance item');
    final remarksField = tester.widget<TextField>(_field('Remarks (optional)'));
    expect(remarksField.maxLines, 3);
    expect(remarksField.controller!.text, isEmpty);
    await _enter(tester, 'Mileage Interval (km)', '5000');
    await _enter(tester, 'Last service odometer (km)', '10000');
    await _enter(
      tester,
      'Remarks (optional)',
      '  Use 5W-30\nReplace the filter too  ',
    );
    await _tap(tester, 'Save interval');
    var saved = (await app.maintenance.list(1, _vehicle.id)).single;
    expect(saved.remarks, 'Use 5W-30\nReplace the filter too');
    expect(find.text(saved.remarks), findsOneWidget);

    await _tap(tester, 'Configure');
    expect(
      tester.widget<TextField>(_field('Remarks (optional)')).controller!.text,
      saved.remarks,
    );
    await _enter(tester, 'Remarks (optional)', 'Use 0W-20');
    await _tap(tester, 'Save interval');
    saved = (await app.maintenance.list(1, _vehicle.id)).single;
    expect(saved.remarks, 'Use 0W-20');
    expect(find.text('Use 0W-20'), findsOneWidget);

    await _tap(tester, 'Configure');
    await _enter(tester, 'Remarks (optional)', '');
    await _tap(tester, 'Save interval');
    expect(
      (await app.maintenance.list(1, _vehicle.id)).single.remarks,
      isEmpty,
    );
    expect(find.text('Use 0W-20'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  _widgetTest(
    'odometer corrections in both directions update every maintenance item',
    (tester) async {
      final app = await _fixture(intervals: true);
      await _showMaintenance(tester, app);
      expect(
        find.textContaining('12000.8 km (estimated from speed)'),
        findsOneWidget,
      );
      expect(find.text('3000 km'), findsOneWidget);
      expect(find.text('8000 km'), findsOneWidget);

      await _tap(tester, 'Correct odometer');
      await _enter(tester, 'Actual odometer (km)', '-1');
      await _tap(tester, 'Save odometer correction');
      expect(find.text('Enter a non-negative whole number'), findsOneWidget);
      expect(app.selectedVehicle!.mileage, 12000);

      await _enter(tester, 'Actual odometer (km)', '11900');
      await _tap(tester, 'Save odometer correction');
      expect(app.selectedVehicle!.mileage, 11900);
      expect((await app.vehicles.list(1)).single.mileage, 11900);
      expect(_field('Actual odometer (km)'), findsNothing);
      tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .jumpTo(0);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('11900.0 km (manual odometer)'),
        findsOneWidget,
      );
      expect(find.text('3100 km'), findsOneWidget);
      expect(find.text('8100 km'), findsOneWidget);
      expect(app.selectedVehicle!.mileageFractionKm, 0);
      expect(app.selectedVehicle!.mileageEstimated, isFalse);
      expect((await app.vehicles.list(1)).single.mileage, 11900);

      await _tap(tester, 'Correct odometer');
      await _enter(tester, 'Actual odometer (km)', '13500');
      await _tap(tester, 'Save odometer correction');
      expect(app.selectedVehicle!.mileage, 13500);
      expect(_field('Actual odometer (km)'), findsNothing);
      tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .jumpTo(0);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('13500.0 km (manual odometer)'),
        findsOneWidget,
      );
      expect(find.text('1500 km'), findsOneWidget);
      expect(find.text('6500 km'), findsOneWidget);
      expect((await app.vehicles.list(1)).single.mileage, 13500);
      expect(
        (await app.maintenance.list(
          1,
          _vehicle.id,
        )).map((item) => item.baselineMileage),
        everyElement(10000),
      );
      expect(await app.maintenance.history(1, _vehicle.id), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
