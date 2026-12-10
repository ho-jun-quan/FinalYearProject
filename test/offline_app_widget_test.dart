import 'dart:async';

import 'package:carcare_mobileapp/app/app_controller.dart';
import 'package:carcare_mobileapp/app/carcare_app.dart';
import 'package:carcare_mobileapp/core/connectivity/internet_monitor.dart';
import 'package:carcare_mobileapp/core/notifications/notification_gateway.dart';
import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/health/health_model.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance_screens.dart';
import 'package:carcare_mobileapp/features/settings/preferences.dart';
import 'package:carcare_mobileapp/features/settings/settings_screen.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicle_screens.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'mock_scanner.dart';
import 'support/memory_record_store.dart';

const _account = Account(id: 1, name: 'Owner', email: 'owner@example.com');
const _vehicle = Vehicle(
  id: 'saved-car',
  ownerId: 1,
  plate: 'WXY1234',
  make: 'Proton',
  model: 'Saga',
  year: 2020,
  mileage: 12000,
);
const _serviceUnavailableNotice =
    'Online · account service unavailable; local features available';

class _RemoteAuth
    implements
        AuthRepository,
        RemoteAccountRepository,
        AccountServiceAvailability {
  final _availability = StreamController<void>.broadcast();
  @override
  Account? currentUser = _account;
  @override
  bool get isRemote => true;
  @override
  bool isOffline = false;
  bool failRevalidation = false;
  int revalidations = 0;
  @override
  Stream<void> get onAvailabilityChanged => _availability.stream;

  void setOffline(bool offline) {
    isOffline = offline;
    _availability.add(null);
  }

  @override
  Future<void> revalidateSession() async {
    revalidations++;
    if (failRevalidation) {
      throw const AuthException('Account service unavailable.');
    }
    setOffline(false);
  }

  Future<void> close() => _availability.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Internet extends InternetMonitor {
  _Internet(bool connected) {
    online = connected;
  }

  @override
  Future<void> start() async {}

  void report(bool connected) {
    online = connected;
    notifyListeners();
  }
}

class _Notifications extends NotificationGateway {
  @override
  Future<void> initialize() async {}
  @override
  Future<void> show(String title, String body, {bool severe = false}) async {}
}

Future<AppController> _app(_RemoteAuth auth, _Internet internet) async {
  final store = MemoryRecordStore();
  final app = AppController(
    database: LocalDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    ),
    store: store,
    auth: auth,
    internet: internet,
    deviceNotifications: _Notifications(),
    healthModel: const UnconfiguredHealthModel(),
    monitor: DiagnosticsMonitor(
      telemetry: TelemetryRepository(store),
      onAlert: (title, body, {bool severe = false}) async {},
      transport: MockScanner({}),
      backgroundWorker: true,
      cancelAlarm: () async {},
    ),
  );
  // Exercise local repositories without native connectivity or notification APIs.
  app.prefs = const AppPreferences(notifications: false);
  await app.vehicles.save(_account.id, _vehicle);
  await app.refresh();
  return app;
}

Future<void> _dispose(
  WidgetTester tester,
  AppController app,
  _RemoteAuth auth,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  app.dispose();
  await auth.close();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
}

void main() {
  sqfliteFfiInit();

  testWidgets(
    'service outage does not replay the online banner and preserves local routes',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final auth = _RemoteAuth();
      final internet = _Internet(true);
      final app = await _app(auth, internet);
      try {
        await tester.pumpWidget(CarCareApp(controller: app));
        await tester.pumpAndSettle();
        expect(app.offlineMode, isFalse);

        // Account checks update state without announcing an internet reconnection.
        auth.setOffline(true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(internet.online, isTrue);
        expect(app.offlineMode, isTrue);
        expect(find.textContaining('Online ·'), findsNothing);
        expect(find.textContaining('Offline ·'), findsNothing);
        expect(app.user, same(_account));
        expect(app.selectedVehicle?.id, _vehicle.id);

        await tester.tap(find.text('Service Intervals'));
        await tester.pumpAndSettle();
        expect(find.byType(MaintenanceView), findsOneWidget);
        expect(find.text('Correct odometer'), findsOneWidget);

        await tester.tap(find.text('Settings').last);
        await tester.pumpAndSettle();
        expect(find.byType(SettingsView), findsOneWidget);
        await tester.tap(find.text('Vehicle management'));
        await tester.pumpAndSettle();
        expect(find.byType(VehicleListScreen), findsOneWidget);
        expect(find.text(_vehicle.displayName), findsOneWidget);
        expect(app.user, same(_account));
        expect(auth.revalidations, 0);
        expect(tester.takeException(), isNull);
      } finally {
        await _dispose(tester, app, auth);
      }
    },
  );

  testWidgets('internet recovery revalidates once and updates offline status', (
    tester,
  ) async {
    final auth = _RemoteAuth()..isOffline = true;
    final internet = _Internet(false);
    final app = await _app(auth, internet);
    try {
      await tester.pumpWidget(CarCareApp(controller: app));
      await tester.pumpAndSettle();
      expect(app.offlineMode, isTrue);
      expect(auth.revalidations, 0);

      internet.report(true);
      await tester.pumpAndSettle();
      expect(auth.revalidations, 1);
      expect(app.offlineMode, isFalse);
      expect(find.text(_serviceUnavailableNotice), findsNothing);
      expect(app.user, same(_account));

      internet.report(true);
      await tester.pumpAndSettle();
      expect(auth.revalidations, 1);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester, app, auth);
    }
  });

  testWidgets('service outage after internet recovery retains local access', (
    tester,
  ) async {
    final auth = _RemoteAuth()
      ..isOffline = true
      ..failRevalidation = true;
    final internet = _Internet(false);
    final app = await _app(auth, internet);
    try {
      await tester.pumpWidget(CarCareApp(controller: app));
      await tester.pumpAndSettle();
      internet.report(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(auth.revalidations, 1);
      expect(app.offlineMode, isTrue);
      expect(find.text(_serviceUnavailableNotice), findsOneWidget);
      expect(find.textContaining('Offline ·'), findsNothing);
      expect(app.user, same(_account));
      expect(app.selectedVehicle?.id, _vehicle.id);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester, app, auth);
    }
  });
}
