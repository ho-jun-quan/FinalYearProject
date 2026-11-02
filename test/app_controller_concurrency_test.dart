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
  Future<void> changePassword(
    String currentPassword,
    String newPassword,
  ) async {}
  @override
  Future<void> deleteAccount(String password) async {
    currentUser = null;
  }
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

Future<AppController> _fixture(_GatedStore store, List<String> events) async {
  final monitor = _RecordingMonitor(store, events);
  final app = AppController(
    database: LocalDatabase(factory: databaseFactoryFfi),
    store: store,
    auth: _FakeAuth(),
    internet: InternetMonitor(),
    deviceNotifications: NotificationGateway(),
    monitor: monitor,
  );
  addTearDown(() async {
    store.releaseAll();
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
}
