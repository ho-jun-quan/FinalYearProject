import 'package:carcare_mobileapp/app/app_controller.dart';
import 'package:carcare_mobileapp/app/carcare_app.dart';
import 'package:carcare_mobileapp/core/connectivity/internet_monitor.dart';
import 'package:carcare_mobileapp/core/notifications/notification_gateway.dart';
import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostic_screens.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:carcare_mobileapp/obd/obd_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'mock_scanner.dart';
import 'support/memory_record_store.dart';

class _CountingStore extends MemoryRecordStore {
  final reads = <String, int>{};

  @override
  Future<List<Map<String, Object?>>> list(
    int ownerId,
    String kind, {
    String? vehicleId,
  }) {
    reads.update(kind, (count) => count + 1, ifAbsent: () => 1);
    return super.list(ownerId, kind, vehicleId: vehicleId);
  }
}

class _TestMonitor extends DiagnosticsMonitor {
  _TestMonitor(TelemetryRepository telemetry)
    : super(
        telemetry: telemetry,
        transport: MockScanner({}),
        backgroundWorker: true,
        cancelAlarm: () async {},
        onAlert: (_, _, {bool severe = false}) async {},
      );

  // Match foreground-service delivery without starting a native scanner.
  void publish() => notifyListeners();

  bool _backgroundEnabled = false;
  int backgroundStarts = 0;
  int backgroundStops = 0;

  @override
  bool get backgroundEnabled => _backgroundEnabled;

  @override
  bool get backgroundRequested => backgroundEnabled;

  @override
  Future<void> startBackground() async {
    backgroundStarts++;
    _backgroundEnabled = true;
    publish();
  }

  @override
  Future<void> stopBackground() async {
    backgroundStops++;
    _backgroundEnabled = false;
    publish();
  }
}

const _vehicle = Vehicle(
  id: 'live-car',
  ownerId: LocalDatabase.guestOwnerId,
  plate: 'LIVE123',
  make: 'Proton',
  model: 'Saga',
  year: 2020,
  mileage: 12000,
);

final _activeApps = <AppController>[];

Future<({AppController app, _TestMonitor monitor, _CountingStore store})>
_fixture({bool withScanner = false}) async {
  final store = _CountingStore();
  final telemetry = TelemetryRepository(store);
  final monitor = _TestMonitor(telemetry);
  final database = LocalDatabase(
    factory: databaseFactoryFfi,
    path: inMemoryDatabasePath,
  );
  final app = AppController(
    database: database,
    store: store,
    auth: LocalAuthRepository(database),
    internet: InternetMonitor(),
    deviceNotifications: NotificationGateway(),
    monitor: monitor,
  );
  _activeApps.add(app);
  await app.vehicles.save(
    app.ownerId,
    withScanner ? _vehicle.copyWith(scannerAddress: 'mock') : _vehicle,
  );
  final time = DateTime.utc(2026, 11, 14);
  await telemetry.saveReading(
    app.ownerId,
    _vehicle.id,
    'rpm',
    ObdReading(800, 'rpm', time),
  );
  await app.refresh();
  monitor.controller
    ..state = 'Connected'
    ..ready = true
    ..rpm = ObdReading(900, 'rpm', time)
    ..fuel = ObdReading(50, '%', time)
    ..speed = ObdReading(30, 'km/h', time)
    ..dtcs = ['P0133']
    ..dtcTime = time;
  return (app: app, monitor: monitor, store: store);
}

void _widgetTest(String description, Future<void> Function(WidgetTester) body) {
  testWidgets(description, (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      for (final app in _activeApps) {
        app.dispose();
      }
      _activeApps.clear();
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
      });
    }
  });
}

Future<void> _showTelemetry(WidgetTester tester, AppController app) async {
  await tester.pumpWidget(CarCareApp(controller: app));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Live Vehicle Telemetry'));
  await tester.pumpAndSettle();
}

Finder _onTelemetry(Type type) => find.descendant(
  of: find.byType(DiagnosticScreen),
  matching: find.byType(type),
);

void main() {
  sqfliteFfiInit();

  _widgetTest(
    'live values update independently without rebuilding the page or reloading saved data',
    (tester) async {
      tester.view.physicalSize = const Size(430, 3200);
      final fixture = await _fixture();
      final sampleReads = fixture.store.reads['telemetry'];
      await _showTelemetry(tester, fixture.app);
      expect(find.text('900.0 rpm'), findsOneWidget);
      expect(find.text('50.0 %'), findsOneWidget);
      expect(find.text('30.0 km/h'), findsOneWidget);
      expect(find.text('Saved telemetry'), findsNothing);
      expect(find.text('Refresh saved readings'), findsNothing);
      expect(find.text('rpm: 800.0 rpm'), findsNothing);
      expect(find.text('Enable background monitoring'), findsNothing);
      expect(find.text('Monitoring'), findsNothing);
      expect(fixture.store.reads['telemetry'], sampleReads);
      expect(find.text('Diagnostic trouble codes'), findsNothing);
      expect(find.text('Read current fault codes'), findsNothing);
      expect(find.textContaining('P0133'), findsNothing);
      expect(find.text('Open Task 1 diagnostic console'), findsNothing);
      final page = tester.widget(_onTelemetry(Scaffold));
      final list = tester.widget(_onTelemetry(ListView));
      final fuel = tester.widget(find.text('50.0 %'));
      final reads = Map<String, int>.of(fixture.store.reads);

      fixture.monitor.controller.rpm = ObdReading(1500, 'rpm', DateTime.now());
      fixture.monitor.publish();
      await tester.pumpAndSettle();

      expect(find.text('1500.0 rpm'), findsOneWidget);
      expect(find.text('900.0 rpm'), findsNothing);
      expect(identical(tester.widget(_onTelemetry(Scaffold)), page), isTrue);
      expect(identical(tester.widget(_onTelemetry(ListView)), list), isTrue);
      expect(identical(tester.widget(find.text('50.0 %')), fuel), isTrue);
      expect(fixture.store.reads, reads);

      fixture.monitor.controller
        ..fuel = ObdReading(49, '%', DateTime.now())
        ..speed = ObdReading(45, 'km/h', DateTime.now());
      fixture.monitor.publish();
      await tester.pumpAndSettle();
      expect(find.text('49.0 %'), findsOneWidget);
      expect(find.text('45.0 km/h'), findsOneWidget);
      expect(fixture.store.reads, reads);

      await fixture.app.vehicles.addEstimatedDistance(
        fixture.app.ownerId,
        _vehicle.id,
        .2,
        expectedOdometerRevision: 0,
      );
      await fixture.monitor.reloadStoredOdometer();
      await tester.pumpAndSettle();
      expect(
        find.text('Odometer: 12000.2 km (estimated from speed)'),
        findsOneWidget,
      );
      expect(identical(tester.widget(_onTelemetry(Scaffold)), page), isTrue);
      expect(identical(tester.widget(_onTelemetry(ListView)), list), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  _widgetTest('Settings toggle starts and stops background monitoring', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 1800);
    final fixture = await _fixture(withScanner: true);
    await tester.pumpWidget(CarCareApp(controller: fixture.app));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();

    final toggle = find.widgetWithText(SwitchListTile, 'Background monitoring');
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(fixture.monitor.backgroundStarts, 0);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(fixture.monitor.backgroundStarts, 1);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(fixture.monitor.backgroundStops, 1);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
  });

  _widgetTest(
    'polling keeps the scroll position and readings handle reconnects',
    (tester) async {
      tester.view.physicalSize = const Size(430, 915);
      final fixture = await _fixture();
      await _showTelemetry(tester, fixture.app);
      await tester.scrollUntilVisible(
        find.text('Engine speed'),
        250,
        scrollable: _onTelemetry(Scrollable),
      );
      await tester.pumpAndSettle();
      final scrollable = tester.state<ScrollableState>(
        _onTelemetry(Scrollable),
      );
      final offset = scrollable.position.pixels;
      final readingPosition = tester.getTopLeft(find.text('Engine speed'));

      fixture.monitor.controller.busy = true;
      fixture.monitor.publish();
      await tester.pump();
      expect(_onTelemetry(LinearProgressIndicator), findsNothing);
      expect(scrollable.position.pixels, offset);
      expect(tester.getTopLeft(find.text('Engine speed')), readingPosition);

      final time = DateTime.now();
      fixture.monitor.controller
        ..busy = false
        ..rpm = ObdReading(null, 'rpm', time, error: 'NO DATA')
        ..fuel = ObdReading(null, '%', time, unsupported: true)
        ..speed = ObdReading(null, 'km/h', time, supportUnknown: true);
      fixture.monitor.publish();
      await tester.pumpAndSettle();
      expect(find.text('Read failed: NO DATA'), findsOneWidget);
      expect(find.text('Unsupported by this ECU'), findsOneWidget);
      expect(find.text('PID support unknown'), findsOneWidget);
      expect(scrollable.position.pixels, offset);

      fixture.monitor.controller.ready = false;
      fixture.monitor.publish();
      await tester.pumpAndSettle();
      expect(find.textContaining('scanner not ready'), findsNWidgets(3));
      fixture.monitor.controller
        ..ready = true
        ..rpm = null;
      fixture.monitor.publish();
      await tester.pumpAndSettle();
      expect(find.text('Waiting for ECU reading'), findsOneWidget);
      fixture.monitor.controller.rpm = ObdReading(1100, 'rpm', time);
      fixture.monitor.publish();
      await tester.pumpAndSettle();
      expect(find.text('1100.0 rpm'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  _widgetTest('appearance settings still update on an open telemetry page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 3200);
    final fixture = await _fixture();
    await _showTelemetry(tester, fixture.app);
    await fixture.app.savePreferences(
      fixture.app.prefs.copyWith(
        theme: 'dark',
        accentValue: Colors.blue.toARGB32(),
        language: 'ms',
      ),
    );
    await tester.pumpAndSettle();
    final materialApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(materialApp.themeMode, ThemeMode.dark);
    expect(materialApp.locale, const Locale('ms', 'MY'));
    expect(
      materialApp.theme!.colorScheme.primary,
      ThemeData(colorSchemeSeed: Colors.blue).colorScheme.primary,
    );
    expect(find.text('900.0 rpm'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
