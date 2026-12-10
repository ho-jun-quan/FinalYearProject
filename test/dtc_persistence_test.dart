import 'dart:io';

import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/core/storage/record_store.dart';
import 'package:carcare_mobileapp/features/diagnostics/dtc_alert_state.dart';
import 'package:carcare_mobileapp/features/diagnostics/dtc_catalog.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/obd/dtc_scan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/memory_record_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  setUpAll(DtcCatalog.load);

  test(
    'acknowledgement survives closing and reopening the real SQLite database',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'carcare-dtc-persistence-',
      );
      LocalDatabase database() => LocalDatabase(
        factory: databaseFactoryFfi,
        path: '${directory.path}/dtc.sqlite',
      );
      var db = database();
      final scan = DtcScan(
        statuses: {
          'P0217': {DtcStatus.confirmed},
        },
        successfulScopes: {DtcStatus.confirmed},
      );
      final definitions = {'P0217': DtcCatalog.lookup('P0217')};
      try {
        var state = DtcAlertState(SqliteRecordStore(db), 0, 'car');
        expect(await state.observe(scan, definitions), {'P0217'});
        await state.acknowledge(Map.of(state.presented));
        await db.close();
        db = database();
        state = DtcAlertState(SqliteRecordStore(db), 0, 'car');
        await state.load();
        expect(await state.observe(scan, definitions), isEmpty);
        expect(state.presented, isEmpty);
        await state.observe(
          const DtcScan(statuses: {}, successfulScopes: {DtcStatus.confirmed}),
          {},
        );
        expect(await state.observe(scan, definitions), {'P0217'});
        expect(state.presented['P0217'], 2);
      } finally {
        await db.close();
        // Only the dedicated test directory created above is removed.
        expect(
          directory.absolute.path.startsWith(
            Directory.systemTemp.absolute.path,
          ),
          isTrue,
        );
        await directory.delete(recursive: true);
      }
    },
  );

  test('unavailable status scopes retain last-known faults; successful scopes can clear them', () async {
    final store = MemoryRecordStore();
    final repo = TelemetryRepository(store);
    final time = DateTime.utc(2026);
    final pending = DtcScan(
      statuses: {
        'P0217': {DtcStatus.pending},
      },
      successfulScopes: {
        DtcStatus.confirmed,
        DtcStatus.pending,
        DtcStatus.permanent,
      },
    );
    await repo.saveDtcs(0, 'car', pending.codes, time, scan: pending);
    final partial = DtcScan(
      statuses: {
        'P0133': {DtcStatus.confirmed},
      },
      successfulScopes: {DtcStatus.confirmed, DtcStatus.permanent},
    );
    final latest = await repo.saveDtcs(
      0,
      'car',
      partial.codes,
      time.add(const Duration(minutes: 1)),
      scan: partial,
    );
    final display = await repo.latestScan(0, 'car');
    expect(display!.codes, ['P0133', 'P0217']);
    expect(display.statusFor('P0217'), {DtcStatus.pending});
    expect(display.successfulScopes.contains(DtcStatus.pending), isFalse);
    // Simulate an older cloud payload retaining only the original code/time fields.
    await store.put(0, 'dtc', latest.id, {
      'id': latest.id,
      'vehicleId': 'car',
      'codes': latest.codes,
      'timestamp': latest.timestamp.toIso8601String(),
    }, vehicleId: 'car');
    expect((await repo.faultHistory(0, 'car')).first.statusFor('P0133'), {
      DtcStatus.confirmed,
    });
    await repo.saveDtcs(
      0,
      'car',
      [],
      time.add(const Duration(minutes: 2)),
      scan: const DtcScan(
        statuses: {},
        successfulScopes: {
          DtcStatus.confirmed,
          DtcStatus.pending,
          DtcStatus.permanent,
        },
      ),
    );
    expect((await repo.latestScan(0, 'car'))!.codes, isEmpty);
  });
}
