import 'dart:async';
import 'dart:convert';

import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/core/storage/record_store.dart';
import 'package:carcare_mobileapp/core/storage/supabase_record_store.dart';
import 'package:carcare_mobileapp/features/auth/remote_account_session.dart';
import 'package:carcare_mobileapp/features/auth/supabase_account_api.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/memory_record_store.dart';

Map<String, Object?> copy(Map row) =>
    Map<String, Object?>.from(jsonDecode(jsonEncode(row)) as Map);

class DataSession implements RemoteAccountSession {
  @override
  int? currentOwnerId = 1;
  bool offline = false, loseResponse = false;
  final records = <String, Map<String, Object?>>{};
  final receipts = <String, Map<String, Object?>>{};
  final calls = <Map<String, Object?>>[];
  Future<void> Function()? beforeWrite;
  int revision = 0;
  String version() => (++revision).toRadixString(16).padLeft(32, '0');
  @override
  Future<Map<String, Object?>> invokeFunction(
    String functionName,
    String action,
    Map<String, Object?> values, {
    required int ownerId,
  }) async {
    expect(functionName, 'client-data');
    expect(ownerId, currentOwnerId);
    if (offline) throw const AccountServiceUnavailableException('Offline');
    if (action == 'snapshot') {
      return {
        'records': records.values.map(copy).toList(),
        'protocols': <Object>[],
      };
    }
    if (action == 'archived') {
      return {
        'records': records.values
            .where((r) => r['kind'] == 'vehicle' && r['deleted'] == true)
            .map(copy)
            .toList(),
      };
    }
    calls.add(copy(values));
    await beforeWrite?.call();
    final requestId = values['requestId'] as String;
    if (receipts[requestId] case final receipt?) return copy(receipt);
    final record = copy(values['record'] as Map);
    final kind = record['kind'] as String, id = record['id'] as String;
    if (kind != 'vehicle' &&
        records['vehicle:${record['vehicleId']}']?['deleted'] == true) {
      throw const SupabaseAccountApiException(
        'Vehicle archived',
        code: 'vehicle_not_found',
        status: 400,
      );
    }
    final key = '$kind:$id';
    final old = records[key];
    if (old != null && old['version'] != record['expectedVersion']) {
      throw const SupabaseAccountApiException(
        'Review cloud changes',
        code: 'data_conflict',
        status: 409,
      );
    }
    final row = {
      ...record,
      'data': record['deleted'] == true ? (old?['data']) : record['data'],
      'remoteId': 'native-$id',
      'version': version(),
    };
    records[key] = copy(row);
    final reply = {'record': copy(row)};
    receipts[requestId] = copy(reply);
    if (loseResponse) {
      loseResponse = false;
      throw const AccountServiceUnavailableException('Response lost');
    }
    return reply;
  }
}

const car = Vehicle(
  id: 'car',
  ownerId: 1,
  plate: 'ABC123',
  make: 'Proton',
  model: 'Saga',
  year: 2020,
  mileage: 12000,
  scannerAddress: 'PRIVATE-BLUETOOTH',
  scannerName: 'My scanner',
  protocolId: 'device-protocol',
);

void main() {
  late MemoryRecordStore local;
  late DataSession session;
  late SupabaseRecordStore store;
  late LocalVehicleRepository vehicles;
  setUp(() {
    local = MemoryRecordStore();
    session = DataSession();
    store = SupabaseRecordStore(
      local: local,
      session: session,
      autoSync: false,
    );
    vehicles = LocalVehicleRepository(store);
  });
  tearDown(() async {
    store.dispose();
    await store.settled;
  });

  test('local edit and upload intent survive offline reopening; device pairing stays private', () async {
    session.offline = true;
    await vehicles.save(1, car);
    await expectLater(
      store.synchronize(1),
      throwsA(isA<AccountServiceUnavailableException>()),
    );
    expect((await vehicles.list(1)).single.scannerAddress, 'PRIVATE-BLUETOOTH');
    store.dispose();
    store = SupabaseRecordStore(
      local: local,
      session: session,
      autoSync: false,
    );
    session.offline = false;
    await store.synchronize(1);
    expect(await store.pending(1), isEmpty);
    final uploaded = jsonEncode(session.calls);
    expect(uploaded.contains('PRIVATE-BLUETOOTH'), isFalse);
    expect(uploaded.contains('device-protocol'), isFalse);
    expect(
      (await LocalVehicleRepository(store).list(1)).single.scannerAddress,
      'PRIVATE-BLUETOOTH',
    );
  });

  test(
    'new device restores the same account vehicles and native versions',
    () async {
      await vehicles.save(1, car);
      await store.synchronize(1);
      final other = SupabaseRecordStore(
        local: MemoryRecordStore(),
        session: session,
        autoSync: false,
      );
      await other.synchronize(1);
      final restored = (await LocalVehicleRepository(other).list(1)).single;
      expect(restored.plate, car.plate);
      expect(restored.scannerAddress, isNull);
      expect(restored.ownerId, 1);
      expect(await other.pending(1), isEmpty);
      other.dispose();
    },
  );

  test('lost response retries the same exact request and creates one native record', () async {
    await vehicles.save(1, car);
    session.loseResponse = true;
    await expectLater(
      store.synchronize(1),
      throwsA(isA<AccountServiceUnavailableException>()),
    );
    await store.synchronize(1);
    expect(session.calls.length, 2);
    expect(session.calls[0], session.calls[1]);
    expect(session.records.length, 1);
    expect(await store.pending(1), isEmpty);
  });

  test('edits made while uploading are preserved and rebased after acknowledgement', () async {
    await vehicles.save(1, car);
    final entered = Completer<void>(), release = Completer<void>();
    session.beforeWrite = () async {
      entered.complete();
      await release.future;
      session.beforeWrite = null;
    };
    final syncing = store.synchronize(1);
    await entered.future;
    await vehicles.overrideMileage(1, car.id, 13000);
    release.complete();
    await syncing;
    expect((await vehicles.list(1)).single.mileage, 13000);
    expect((await store.pending(1)).length, 1);
    await store.synchronize(1);
    expect((session.records['vehicle:car']!['data'] as Map)['mileage'], 13000);
    expect(await store.pending(1), isEmpty);
  });

  test(
    'native changes preserve pending local edit until user chooses cloud',
    () async {
      await vehicles.save(1, car);
      await store.synchronize(1);
      await vehicles.overrideMileage(1, car.id, 13000);
      final cloud = session.records['vehicle:car']!;
      session.records['vehicle:car'] = {
        ...cloud,
        'version': session.version(),
        'data': {...cloud['data'] as Map, 'mileage': 14000},
      };
      await store.synchronize(1);
      expect((await vehicles.list(1)).single.mileage, 13000);
      expect((await store.pending(1)).single['errorCode'], 'data_conflict');
      await store.resolve(1, 'vehicle:car', useCloud: true);
      expect((await vehicles.list(1)).single.mileage, 14000);
      expect(await store.pending(1), isEmpty);
    },
  );

  test(
    'explicit local conflict resolution uses refreshed cloud version',
    () async {
      await vehicles.save(1, car);
      await store.synchronize(1);
      await vehicles.overrideMileage(1, car.id, 13000);
      session.records['vehicle:car']!['version'] = session.version();
      await store.synchronize(1);
      await store.resolve(1, 'vehicle:car', useCloud: false);
      expect(
        (session.records['vehicle:car']!['data'] as Map)['mileage'],
        13000,
      );
      expect(await store.pending(1), isEmpty);
    },
  );

  test(
    'new observation queue coalesces by metric and keeps the latest timestamp',
    () async {
      await vehicles.save(1, car);
      for (var i = 0; i < 30; i++) {
        await store.put(1, 'telemetry', 'rpm-$i', {
          'id': 'rpm-$i',
          'vehicleId': 'car',
          'metric': 'rpm',
          'value': 800 + i,
          'unit': 'rpm',
          'timestamp': DateTime.utc(2026, 1, 1, 0, 0, i).toIso8601String(),
        }, vehicleId: 'car');
      }
      await store.put(1, 'telemetry', 'older', {
        'id': 'older',
        'vehicleId': 'car',
        'metric': 'rpm',
        'value': 1,
        'unit': 'rpm',
        'timestamp': DateTime.utc(2025).toIso8601String(),
      }, vehicleId: 'car');
      final pending = await store.pending(1);
      expect(pending.length, 2);
      final reading = pending.singleWhere(
        (r) => (r['record'] as Map)['kind'] == 'telemetry',
      );
      expect(((reading['record'] as Map)['data'] as Map)['value'], 829);
      expect((await store.list(1, 'telemetry')).length, 31);
    },
  );

  test('vehicle removal queues archive and removes child upload intents without sending a booking', () async {
    await vehicles.save(1, car);
    await store.synchronize(1);
    await store.put(1, 'interval', 'oil', {
      'id': 'oil',
      'vehicleId': 'car',
    }, vehicleId: 'car');
    await store.put(1, 'booking', 'draft', {
      'id': 'draft',
      'vehicleId': 'car',
    }, vehicleId: 'car');
    await vehicles.delete(1, 'car');
    expect((await store.pending(1)).length, 1);
    await store.synchronize(1);
    expect(session.records['vehicle:car']!['deleted'], true);
    expect(await vehicles.list(1), isEmpty);
    expect(
      session.calls.every((c) => (c['record'] as Map)['kind'] == 'vehicle'),
      true,
    );
  });

  test(
    'a remote archive cannot silently remove pending interval changes',
    () async {
      await vehicles.save(1, car);
      await store.synchronize(1);
      await store.put(1, 'interval', 'oil', {
        'id': 'oil',
        'vehicleId': 'car',
        'name': 'Oil',
      }, vehicleId: 'car');
      session.records['vehicle:car'] = {
        ...session.records['vehicle:car']!,
        'deleted': true,
        'data': null,
        'version': session.version(),
      };
      await store.synchronize(1);
      expect(await store.list(1, 'interval'), isNotEmpty);
      expect((await store.pending(1)).single['errorCode'], 'vehicle_not_found');
      await store.resolve(1, 'interval:oil', useCloud: true);
      expect(await vehicles.list(1), isEmpty);
    },
  );

  test('a changed account during a network request cannot import another account cache', () async {
    await vehicles.save(1, car);
    final entered = Completer<void>(), release = Completer<void>();
    session.beforeWrite = () async {
      entered.complete();
      await release.future;
    };
    final syncing = store.synchronize(1);
    await entered.future;
    session.currentOwnerId = 2;
    release.complete();
    await expectLater(syncing, throwsStateError);
    expect(await local.list(2, 'vehicle'), isEmpty);
    expect(await local.list(1, 'syncMutation'), isNotEmpty);
  });

  test(
    'maintenance history and interval resets use the synchronized shared store',
    () async {
      await vehicles.save(1, car);
      final maintenance = LocalMaintenanceRepository(store);
      final interval = MaintenanceInterval.create(
        vehicleId: 'car',
        name: 'Oil',
        kmInterval: 10000,
        daysInterval: 180,
        baselineMileage: 0,
        baselineDate: DateTime.utc(2025),
        remarks: 'Handbook grade',
      );
      await maintenance.save(1, interval);
      await maintenance.reset(
        1,
        interval,
        mileage: 12000,
        at: DateTime.utc(2026),
        notes: 'Changed filter',
      );
      await store.synchronize(1);
      expect(session.calls.map((c) => (c['record'] as Map)['kind']).toList(), [
        'vehicle',
        'interval',
        'serviceRecord',
      ]);
      expect(
        (await maintenance.history(1, 'car')).single.notes,
        'Changed filter',
      );
    },
  );

  test('portal templates enrich diagnostic descriptions without lowering offline safety severity', () async {
    await store.put(1, 'dtcProtocol', 'P0217', {
      'id': 'P0217',
      'code': 'P0217',
      'description': 'Portal over-temperature protocol',
      'severity': 'Low',
      'systemCategory': 'Cooling',
      'defaultTasks': ['Check cooling system'],
    });
    final telemetry = TelemetryRepository(store);
    final snapshot = await telemetry.saveDtcs(1, 'car', [
      'P0217',
    ], DateTime.utc(2026));
    expect(snapshot.severe, true);
    expect(
      snapshot.definitions.single.description,
      'Portal over-temperature protocol',
    );
    expect(
      (await telemetry.latestFaults(1, 'car'))!.definitions.single.defaultTasks,
      ['Check cooling system'],
    );
  });

  test(
    'maintenance upload timestamps identify the original instant in UTC',
    () async {
      await vehicles.save(1, car);
      const date = '2026-01-01T00:00:00.000';
      await store.put(1, 'interval', 'oil', {
        'id': 'oil',
        'vehicleId': 'car',
        'name': 'Oil',
        'kmInterval': 10000,
        'daysInterval': 180,
        'baselineMileage': 0,
        'baselineDate': date,
        'remarks': '',
      }, vehicleId: 'car');
      final mutation = (await store.pending(1))
          .firstWhere((row) => (row['record'] as Map)['kind'] == 'interval');
      final uploaded =
          ((mutation['record'] as Map)['data'] as Map)['baselineDate']
              as String;
      expect(uploaded, DateTime.parse(date).toUtc().toIso8601String());
      expect(uploaded.endsWith('Z'), true);
    },
  );

  test(
    'archived vehicles restore their original identity and native data',
    () async {
      await vehicles.save(1, car);
      await store.synchronize(1);
      await vehicles.delete(1, 'car');
      await store.synchronize(1);
      final archived = (await store.archivedVehicles(1)).single;
      expect((archived['data'] as Map)['plate'], car.plate);
      expect(await vehicles.list(1), isEmpty);
      await store.restoreVehicle(1, archived);
      expect((await vehicles.list(1)).single.id, 'car');
      expect((await vehicles.list(1)).single.mileage, car.mileage);
      expect(await store.archivedVehicles(1), isEmpty);
      expect(await store.pending(1), isEmpty);
      expect(session.records['vehicle:car']!['remoteId'], 'native-car');
    },
  );

  test(
    'background-engine raw mileage is discovered before pulling cloud data',
    () async {
      await vehicles.save(1, car);
      await store.synchronize(1);
      var workerActive = true;
      store.canSync = () => !workerActive;
      await expectLater(
        store.resolve(1, 'vehicle:car', useCloud: true),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('background monitoring'),
          ),
        ),
      );
      await expectLater(
        store.restoreVehicle(1, {}),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('background monitoring'),
          ),
        ),
      );
      await LocalVehicleRepository(local)
          .addEstimatedDistance(1, car.id, 1.75, expectedOdometerRevision: 0);
      final before = session.calls.length;
      await store.synchronize(1);
      expect(session.calls.length, before);
      workerActive = false;
      await store.synchronize(1);
      final data = session.records['vehicle:car']!['data'] as Map;
      expect(data['mileage'], 12001);
      expect(data['mileageFractionKm'], .75);
      expect(await store.pending(1), isEmpty);
      final count = session.calls.length;
      await store.synchronize(1);
      expect(
        session.calls.length,
        count,
        reason: 'unchanged cached values are not uploaded again',
      );
    },
  );

  test(
    'an unchanged legacy cache can adopt the matching native version safely',
    () async {
      await vehicles.save(1, car);
      await store.synchronize(1);
      final legacy = MemoryRecordStore();
      await LocalVehicleRepository(legacy).save(1, car);
      final upgraded = SupabaseRecordStore(
        local: legacy,
        session: session,
        autoSync: false,
      );
      await upgraded.synchronize(1);
      expect(await upgraded.pending(1), isEmpty);
      expect(
        (await LocalVehicleRepository(upgraded).list(1)).single.mileage,
        12000,
      );
      upgraded.dispose();
    },
  );

  test(
    'real SQLite cache restores cloud IDs and resolves version conflicts',
    () async {
      sqfliteFfiInit();
      final database = LocalDatabase(
        factory: databaseFactoryFfi,
        path: inMemoryDatabasePath,
      );
      final db = await database.database;
      await db.insert('users', {
        'id': 1,
        'name': 'Test',
        'email': 'roundtrip@example.invalid',
        'password_hash': 'unused',
        'password_salt': 'unused',
        'password_iterations': 1,
        'created_at': 0,
      });
      final sql = SupabaseRecordStore(
        local: SqliteRecordStore(database),
        session: session,
        autoSync: false,
      );
      final repository = LocalVehicleRepository(sql);
      await repository.save(1, car);
      await sql.synchronize(1);
      await repository.overrideMileage(1, 'car', 14000);
      final cloud = session.records['vehicle:car']!;
      session.records['vehicle:car'] = {
        ...cloud,
        'version': session.version(),
        'data': {...cloud['data'] as Map, 'mileage': 13000},
      };
      await sql.synchronize(1);
      expect((await sql.pending(1)).single['errorCode'], 'data_conflict');
      await sql.resolve(1, 'vehicle:car', useCloud: true);
      expect((await repository.list(1)).single.id, 'car');
      expect((await repository.list(1)).single.mileage, 13000);
      expect(
        (await repository.list(1)).single.scannerAddress,
        car.scannerAddress,
      );
      sql.dispose();
      await sql.settled;
      await database.close();
    },
  );

  test(
    'SQLite rolls back an edit when its upload intent cannot be stored',
    () async {
      sqfliteFfiInit();
      final database = LocalDatabase(
        factory: databaseFactoryFfi,
        path: inMemoryDatabasePath,
      );
      final db = await database.database;
      await db.insert('users', {
        'id': 1,
        'name': 'Test',
        'email': 'sqlite@example.invalid',
        'password_hash': 'unused',
        'password_salt': 'unused',
        'password_iterations': 1,
        'created_at': 0,
      });
      await db.execute(
        "CREATE TRIGGER reject_sync BEFORE INSERT ON records WHEN NEW.kind='syncMutation' BEGIN SELECT RAISE(ABORT,'test failure'); END",
      );
      final sql = SupabaseRecordStore(
        local: SqliteRecordStore(database),
        session: session,
        autoSync: false,
      );
      await expectLater(
        LocalVehicleRepository(sql).save(1, car),
        throwsA(isA<DatabaseException>()),
      );
      expect(await sql.list(1, 'vehicle'), isEmpty);
      expect(await sql.pending(1), isEmpty);
      sql.dispose();
      await sql.settled;
      await database.close();
    },
  );
}
