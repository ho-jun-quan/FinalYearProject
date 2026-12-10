import 'dart:async';

import 'package:carcare_mobileapp/app/app_controller.dart';
import 'package:carcare_mobileapp/core/connectivity/internet_monitor.dart';
import 'package:carcare_mobileapp/core/notifications/notification_gateway.dart';
import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:carcare_mobileapp/obd/obd_session.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'mock_scanner.dart';
import 'support/memory_record_store.dart';

const _account = Account(id: 1, name: 'Owner', email: 'owner@example.com');
const _first = Vehicle(
  id: 'first',
  ownerId: 1,
  plate: 'AAA1',
  make: 'Proton',
  model: 'Saga',
  year: 2020,
  mileage: 12000,
);
const _second = Vehicle(
  id: 'second',
  ownerId: 1,
  plate: 'BBB2',
  make: 'Perodua',
  model: 'Myvi',
  year: 2022,
  mileage: 5000,
);

class _FakeAuth implements AuthRepository {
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

class _CleanupFailureAuth extends _FakeAuth {
  @override
  Future<void> deleteAccount() async {
    currentUser = null;
    throw StateError('Remote deletion succeeded; local cleanup failed.');
  }

  @override
  Future<void> logout() async {
    currentUser = null;
    throw StateError('Device credential cleanup failed.');
  }
}

class _FakeNotificationsPlugin implements FlutterLocalNotificationsPlugin {
  @override
  Future<void> cancelAll() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeNotificationGateway extends NotificationGateway {
  final _testPlugin = _FakeNotificationsPlugin();
  @override
  FlutterLocalNotificationsPlugin get plugin => _testPlugin;
}

class _ReadGate {
  final started = Completer<void>();
  final release = Completer<void>();
}

class _GatedStore extends MemoryRecordStore {
  _GatedStore(this.events);
  final List<String> events;
  _ReadGate? _nextGate;
  final _gates = <_ReadGate>[];
  _ReadGate blockNextVehicleRead() {
    final gate = _ReadGate();
    _gates.add(gate);
    _nextGate = gate;
    return gate;
  }

  @override
  Future<List<Map<String, Object?>>> list(
    int ownerId,
    String kind, {
    String? vehicleId,
  }) async {
    final gate = kind == 'vehicle' ? _nextGate : null;
    if (gate != null) _nextGate = null;
    // Capture the obsolete snapshot before blocking, as an actual in-flight
    // SQLite read could return after a subsequent vehicle mutation.
    final snapshot = await super.list(ownerId, kind, vehicleId: vehicleId);
    if (gate != null) {
      gate.started.complete();
      await gate.release.future;
    }
    return snapshot;
  }

  @override
  Future<void> removeVehicle(int ownerId, String vehicleId) async {
    await super.removeVehicle(ownerId, vehicleId);
    events.add('deleted:$vehicleId');
  }

  void releaseAll() {
    for (final gate in _gates) {
      if (!gate.release.isCompleted) gate.release.complete();
    }
  }
}

class _RecordingMonitor extends DiagnosticsMonitor {
  _RecordingMonitor(_GatedStore store, this.events)
    : super(
        telemetry: TelemetryRepository(store),
        onAlert: (String title, String body, {bool severe = false}) async {},
        transport: MockScanner({}),
        backgroundWorker: true,
        cancelAlarm: () async {},
      );
  final List<String> events;
  _ReadGate? _nextDisconnectGate;
  final _disconnectGates = <_ReadGate>[];

  _ReadGate blockNextDisconnect() {
    final gate = _ReadGate();
    _disconnectGates.add(gate);
    _nextDisconnectGate = gate;
    return gate;
  }

  void releaseDisconnects() {
    for (final gate in _disconnectGates) {
      if (!gate.release.isCompleted) gate.release.complete();
    }
  }

  @override
  Future<void> disconnect() async {
    final gate = _nextDisconnectGate;
    _nextDisconnectGate = null;
    if (gate != null) {
      gate.started.complete();
      await gate.release.future;
    }
    await super.disconnect();
  }

  @override
  Future<void> bind({
    required int ownerId,
    required String vehicleId,
    required String? scannerAddress,
    required String? scannerName,
  }) async {
    events.add('bind:$vehicleId');
    await super.bind(
      ownerId: ownerId,
      vehicleId: vehicleId,
      scannerAddress: scannerAddress,
      scannerName: scannerName,
    );
  }
}

Future<AppController> _fixture(
  _GatedStore store,
  List<String> events, {
  NotificationGateway? notifications,
  AuthRepository? auth,
}) async {
  final monitor = _RecordingMonitor(store, events);
  final app = AppController(
    database: LocalDatabase(factory: databaseFactoryFfi),
    store: store,
    auth: auth ?? _FakeAuth(),
    internet: InternetMonitor(),
    deviceNotifications: notifications ?? NotificationGateway(),
    monitor: monitor,
  );
  addTearDown(() async {
    store.releaseAll();
    monitor.releaseDisconnects();
    await monitor.unbind();
    app.dispose();
  });
  await app.vehicles.save(1, _first);
  await app.vehicles.save(1, _second);
  for (final vehicle in [_first, _second]) {
    await app.maintenance.save(
      1,
      MaintenanceInterval.create(
        vehicleId: vehicle.id,
        name: 'Oil for ${vehicle.id}',
        kmInterval: 10000,
        daysInterval: 0,
        baselineMileage: vehicle.mileage,
        baselineDate: DateTime.now().subtract(const Duration(days: 1)),
      ),
    );
  }
  await app.signedIn();
  expect(app.selectedVehicle?.id, _first.id);
  return app;
}

void _publishSpeed(DiagnosticsMonitor monitor, ObdReading reading) {
  monitor.controller.ready = true;
  monitor.controller.bluetoothConnected = true;
  monitor.controller.speed = reading;
  // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
  monitor.controller.notifyListeners();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('booking dossiers do not attach disconnected PID history or stale fault codes as current', () async {
    final events = <String>[];
    final store = _GatedStore(events);
    final app = await _fixture(store, events);
    await app.telemetry.saveReading(
      1,
      _first.id,
      'rpm',
      ObdReading(900, 'rpm', DateTime.now()),
    );
    await app.telemetry.saveDtcs(1, _first.id, [
      'P0301',
    ], DateTime.now().subtract(const Duration(hours: 1)));
    final dossier = await app.captureBookingDiagnostics(1, _first.id);
    expect(dossier['dtcCodes'], isEmpty);
    final snapshot = dossier['telemetrySnapshot'] as Map;
    expect(snapshot['samples'], isEmpty);
    expect(snapshot['source'], 'unavailable');
  });

  for (final deleting in [true, false]) {
    test(
      '${deleting ? 'deletion' : 'logout'} clears published account data even when final cleanup throws',
      () async {
        final events = <String>[];
        final store = _GatedStore(events);
        final app = await _fixture(
          store,
          events,
          auth: _CleanupFailureAuth(),
          notifications: _FakeNotificationGateway(),
        );
        expect(app.vehicleList, isNotEmpty);
        var notifications = 0;
        app.addListener(() => notifications++);
        await expectLater(
          deleting ? app.deleteAccount() : app.logout(),
          throwsStateError,
        );
        expect(app.user, isNull);
        expect(app.vehicleList, isEmpty);
        expect(app.selectedVehicle, isNull);
        expect(app.intervals, isEmpty);
        expect(app.diagnostics.boundOwnerId, isNull);
        expect(notifications, greaterThan(0));
      },
    );
  }

  test(
    'a second deletion reports that an account operation is in progress',
    () async {
      final events = <String>[];
      final store = _GatedStore(events);
      final app = await _fixture(store, events);
      final gate = store.blockNextVehicleRead();
      final pendingRefresh = app.refresh();
      await gate.started.future;
      final deleting = app.deleteAccount();
      await expectLater(app.deleteAccount(), throwsA(isA<AuthException>()));
      expect(app.user, isNotNull);
      gate.release.complete();
      await pendingRefresh;
      await deleting;
      expect(app.user, isNull);
    },
  );

  test('a delayed refresh cannot overwrite the latest selected vehicle or its intervals', () async {
    final events = <String>[];
    final store = _GatedStore(events);
    final app = await _fixture(store, events);
    final incoherentSnapshots = <String>[];
    app.addListener(() {
      if (app.intervals.any(
        (item) => item.vehicleId != app.selectedVehicle?.id,
      )) {
        incoherentSnapshots.add(app.selectedVehicle?.id ?? 'none');
      }
    });
    final gate = store.blockNextVehicleRead();
    final obsoleteRefresh = app.refresh();
    await gate.started.future;
    final latestSelection = app.selectVehicle(_second.id);
    expect(app.selectedVehicle?.id, _second.id);
    expect(app.intervals, isEmpty);
    gate.release.complete();
    await Future.wait([obsoleteRefresh, latestSelection]);
    expect(app.selectedVehicle?.id, _second.id);
    expect(app.diagnostics.boundVehicleId, _second.id);
    expect(app.intervals, hasLength(1));
    expect(app.intervals.single.vehicleId, _second.id);
    expect(incoherentSnapshots, isEmpty);
  });

  test('vehicle deletion cannot race a refresh into rebinding the deleted vehicle', () async {
    final events = <String>[];
    final store = _GatedStore(events);
    final app = await _fixture(store, events);
    await store.put(1, 'dtc', 'old-fault', {
      'id': 'old-fault',
    }, vehicleId: _first.id);
    final gate = store.blockNextVehicleRead();
    final obsoleteRefresh = app.refresh();
    await gate.started.future;
    final deletion = app.deleteVehicle(_first.id);
    // Mimic the periodic refresh firing while deletion is waiting on the read.
    final timerRefresh = app.refresh();
    gate.release.complete();
    await Future.wait([obsoleteRefresh, deletion, timerRefresh]);
    expect(app.vehicleList.map((vehicle) => vehicle.id), [_second.id]);
    expect(app.selectedVehicle?.id, _second.id);
    expect(app.diagnostics.boundVehicleId, _second.id);
    expect(app.intervals.single.vehicleId, _second.id);
    expect(await store.list(1, 'dtc', vehicleId: _first.id), isEmpty);
    expect(await store.list(1, 'interval', vehicleId: _first.id), isEmpty);
    final deletedAt = events.indexOf('deleted:${_first.id}');
    expect(deletedAt, greaterThanOrEqualTo(0));
    expect(events.skip(deletedAt + 1), isNot(contains('bind:${_first.id}')));
  });

  test('a save draining monitoring completes before deletion can remove its vehicle', () async {
    final events = <String>[];
    final store = _GatedStore(events);
    final app = await _fixture(store, events);
    final gate = (app.diagnostics as _RecordingMonitor).blockNextDisconnect();
    final saving = app.saveVehicle(
      app.selectedVehicle!.copyWith(model: 'Saga FLX'),
      resumeMonitoring: false,
    );
    await gate.started.future;
    final deleting = app.deleteVehicle(_first.id);
    await Future<void>.delayed(Duration.zero);
    expect(events, isNot(contains('deleted:${_first.id}')));
    gate.release.complete();
    await Future.wait([saving, deleting]);
    expect((await app.vehicles.list(1)).map((vehicle) => vehicle.id), [
      _second.id,
    ]);
    expect(app.selectedVehicle?.id, _second.id);
    expect(app.diagnostics.boundVehicleId, _second.id);
  });

  test('logout waits for an in-flight odometer correction before clearing the account', () async {
    final events = <String>[];
    final store = _GatedStore(events);
    final app = await _fixture(
      store,
      events,
      notifications: _FakeNotificationGateway(),
    );
    final gate = store.blockNextVehicleRead();
    final correcting = app.correctOdometer(app.selectedVehicle!, 11000);
    await gate.started.future;
    final loggingOut = app.logout();
    await Future<void>.delayed(Duration.zero);
    expect(app.user?.id, 1);
    gate.release.complete();
    await Future.wait([correcting, loggingOut]);
    expect(app.user, isNull);
    expect(app.selectedVehicle, isNull);
    expect(app.vehicleList, isEmpty);
    expect(app.diagnostics.boundVehicleId, isNull);
    final corrected = (await app.vehicles.list(1))
        .firstWhere((vehicle) => vehicle.id == _first.id);
    expect(corrected.mileage, 11000);
    expect(corrected.odometerRevision, 1);
  });

  test('live distance updates remaining mileage and metadata edits preserve its fraction', () async {
    final events = <String>[];
    final store = _GatedStore(events);
    final app = await _fixture(store, events);
    await app.vehicles.addEstimatedDistance(
      1,
      _first.id,
      .95,
      expectedOdometerRevision: 0,
    );
    await app.refresh();
    final time = DateTime.now().subtract(const Duration(seconds: 8));
    _publishSpeed(app.diagnostics, ObdReading(60, 'km/h', time));
    _publishSpeed(
      app.diagnostics,
      ObdReading(60, 'km/h', time.add(const Duration(seconds: 2))),
    );
    _publishSpeed(
      app.diagnostics,
      ObdReading(120, 'km/h', time.add(const Duration(seconds: 4))),
    );
    await app.diagnostics.disconnect();
    // No app refresh is requested after the speed samples.
    final live = app.selectedVehicle!;
    expect(live.estimatedOdometerKm, closeTo(12001 + 1 / 30, 1e-8));
    expect(app.intervals.single.status(live.mileage).remainingKm, 9999);
    expect(
      app.vehicleList
          .firstWhere((vehicle) => vehicle.id == live.id)
          .estimatedOdometerKm,
      closeTo(live.estimatedOdometerKm, 1e-8),
    );
    await app.saveVehicle(
      live.copyWith(model: 'Saga FLX'),
      resumeMonitoring: false,
    );
    final saved = (await app.vehicles.list(1))
        .firstWhere((vehicle) => vehicle.id == _first.id);
    expect(saved.model, 'Saga FLX');
    expect(saved.mileageFractionKm, closeTo(1 / 30, 1e-8));
    expect(saved.mileageEstimated, isTrue);
    expect(saved.odometerRevision, 0);
  });
}
