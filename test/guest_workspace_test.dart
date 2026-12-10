import 'dart:async';
import 'dart:io';

import 'package:carcare_mobileapp/app/app_controller.dart';
import 'package:carcare_mobileapp/core/connectivity/internet_monitor.dart';
import 'package:carcare_mobileapp/core/notifications/notification_gateway.dart';
import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/core/storage/record_store.dart';
import 'package:carcare_mobileapp/core/storage/supabase_record_store.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/auth/remote_account_session.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/health/chat_repository.dart';
import 'package:carcare_mobileapp/features/health/health_model.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance.dart';
import 'package:carcare_mobileapp/features/settings/preferences.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:carcare_mobileapp/obd/obd_session.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'mock_scanner.dart';

class _Database extends LocalDatabase {
  _Database(String path) : super(factory: databaseFactoryFfi, path: path);
  final closed = Completer<void>();
  @override
  Future<void> close() async {
    await super.close();
    if (!closed.isCompleted) closed.complete();
  }
}

class _Internet extends InternetMonitor {
  _Internet() {
    online = false;
  }
  @override
  Future<void> start() async {}
}

class _Plugin implements FlutterLocalNotificationsPlugin {
  @override
  Future<void> cancelAll() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Notifications extends NotificationGateway {
  final _testPlugin = _Plugin();
  @override
  FlutterLocalNotificationsPlugin get plugin => _testPlugin;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> show(String title, String body, {bool severe = false}) async {}
}

class _SignedOutSession implements RemoteAccountSession {
  int calls = 0;
  @override
  int? get currentOwnerId => null;
  @override
  Future<Map<String, Object?>> invokeFunction(
    String functionName,
    String action,
    Map<String, Object?> values, {
    required int ownerId,
  }) async {
    calls++;
    throw StateError('Guest records must never reach the network.');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  const guest = LocalDatabase.guestOwnerId;
  late Directory directory;
  final apps = <AppController>[];

  Future<AppController> open() async {
    final database = _Database('${directory.path}/carcare.db');
    final store = SqliteRecordStore(database);
    final app = AppController(
      database: database,
      store: store,
      auth: LocalAuthRepository(
        database,
        tokenStore: MemorySessionTokenStore(),
      ),
      internet: _Internet(),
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
    apps.add(app);
    await app.initialize();
    return app;
  }

  Future<void> close(AppController app) async {
    apps.remove(app);
    app.dispose();
    await (app.database as _Database).closed.future;
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('carcare_guest_');
  });
  tearDown(() async {
    for (final app in apps.toList()) {
      await close(app);
    }
    await directory.delete(recursive: true);
  });

  Vehicle vehicle(String id) => Vehicle(
    id: id,
    ownerId: guest,
    plate: id,
    make: 'Proton',
    model: 'Saga',
    year: 2020,
    mileage: 12000,
  );

  test('signed-out local features survive a full SQLite reopen', () async {
    var app = await open();
    expect(app.user, isNull);
    expect(app.ownerId, guest);
    await app.savePreferences(
      const AppPreferences(notifications: false, theme: 'dark'),
    );
    await app.saveVehicle(vehicle('GUEST123'));
    final interval = MaintenanceInterval.create(
      vehicleId: app.selectedVehicle!.id,
      name: 'Engine oil',
      kmInterval: 5000,
      daysInterval: 180,
      baselineMileage: 12000,
      baselineDate: DateTime.now(),
    );
    await app.maintenance.save(guest, interval);
    await app.maintenance.reset(guest, interval, mileage: 12000);
    await app.correctOdometer(app.selectedVehicle!, 12500);
    await app.telemetry.saveReading(
      guest,
      interval.vehicleId,
      'rpm',
      ObdReading(850, 'rpm', DateTime.now()),
    );
    await app.telemetry.saveDtcs(guest, interval.vehicleId, [
      'P0300',
    ], DateTime.now());
    await HealthChatRepository(
      app.store,
      app.vehicles,
    ).append(guest, interval.vehicleId, 'user', 'Explain the recorded RPM.');
    await app.notifyLocal('Saved alert', 'A local reminder');
    await app.saveVehicle(vehicle('OTHER456'));
    await app.selectVehicle('GUEST123');
    expect(app.diagnostics.boundOwnerId, guest);
    await close(app);

    app = await open();
    expect(app.user, isNull);
    expect(app.vehicleList, hasLength(2));
    await app.selectVehicle('GUEST123');
    expect(app.selectedVehicle!.mileage, 12500);
    expect(app.intervals.single.name, 'Engine oil');
    expect(
      await app.maintenance.history(guest, interval.vehicleId),
      hasLength(1),
    );
    expect(
      (await app.telemetry.samples(guest, interval.vehicleId)).single.value,
      850,
    );
    expect(
      (await app.telemetry.latestFaults(guest, interval.vehicleId))!.codes,
      ['P0300'],
    );
    expect(
      await app.assistant.history(guest, interval.vehicleId),
      hasLength(1),
    );
    final summary = await app.assistant.summarize(
      guest,
      interval.vehicleId,
      generate: false,
    );
    expect(summary, isNotNull);
    expect(
      app.notifications.any((item) => item.title == 'Saved alert'),
      isTrue,
    );
    expect(app.prefs.theme, 'dark');
    await app.deleteVehicle('OTHER456');
    expect(app.vehicleList, hasLength(1));
    expect(
      await (await app.database.database).rawQuery('PRAGMA foreign_key_check'),
      isEmpty,
    );
  });

  test(
    'sign-in and sign-out isolate account records and restore guest data',
    () async {
      final app = await open();
      await app.savePreferences(
        const AppPreferences(notifications: false, theme: 'dark'),
      );
      await app.saveVehicle(vehicle('GUEST123'));
      const password = 'Carcare!2026';
      final account = await app.auth.register(
        name: 'Owner',
        email: 'owner@example.com',
        password: password,
      );
      await app.auth.login(account.email, password, rememberMe: false);
      await app.signedIn();
      expect(app.ownerId, account.id);
      expect(app.vehicleList, isEmpty);
      expect(app.prefs.theme, 'system');
      await app.saveVehicle(
        Vehicle(
          id: 'ACCOUNT456',
          ownerId: account.id,
          plate: 'ACCOUNT456',
          make: 'Perodua',
          model: 'Myvi',
          year: 2022,
          mileage: 5000,
        ),
      );
      await app.logout();
      expect(app.user, isNull);
      expect(app.ownerId, guest);
      expect(app.vehicleList.single.id, 'GUEST123');
      expect(app.diagnostics.boundOwnerId, guest);
      expect(app.prefs.theme, 'dark');
      expect((await app.vehicles.list(account.id)).single.id, 'ACCOUNT456');
    },
  );

  test('cloud store keeps guest writes and deletions entirely local', () async {
    final database = _Database('${directory.path}/cloud.db');
    final local = SqliteRecordStore(database);
    final session = _SignedOutSession();
    final cloud = SupabaseRecordStore(local: local, session: session);
    try {
      final vehicles = LocalVehicleRepository(cloud);
      await vehicles.save(guest, vehicle('GUEST123'));
      final telemetry = TelemetryRepository(cloud);
      await telemetry.saveDtcs(guest, 'GUEST123', ['P0300'], DateTime.now());
      final interval = MaintenanceInterval.create(
        vehicleId: 'GUEST123',
        name: 'Oil',
        kmInterval: 5000,
        daysInterval: 0,
        baselineMileage: 12000,
        baselineDate: DateTime.now(),
      );
      final maintenance = LocalMaintenanceRepository(cloud);
      await maintenance.save(guest, interval);
      await maintenance.delete(guest, interval);
      expect(await local.list(guest, 'interval'), isEmpty);
      expect(await telemetry.latestFaults(guest, 'GUEST123'), isNotNull);
      await vehicles.delete(guest, 'GUEST123');
      expect(await local.list(guest, 'vehicle'), isEmpty);
      expect(await local.list(guest, 'dtc'), isEmpty);
      expect(await local.list(guest, 'syncMutation'), isEmpty);
      expect(session.calls, 0);
      expect(cloud.pendingCount, 0);
    } finally {
      cloud.dispose();
      await database.close();
    }
  });
}
