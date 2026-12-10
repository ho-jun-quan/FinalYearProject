import 'dart:convert';

import 'package:carcare_mobileapp/features/bookings/bookings.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/dtc_alert_state.dart';
import 'package:carcare_mobileapp/features/diagnostics/dtc_catalog.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/obd/dtc_scan.dart';
import 'package:carcare_mobileapp/obd/elm_channel.dart';
import 'package:carcare_mobileapp/obd/obd_parser.dart';
import 'package:carcare_mobileapp/obd/obd_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mock_scanner.dart';
import 'support/memory_record_store.dart';

DtcScan scan(Map<String, Set<DtcStatus>> statuses, {Set<DtcStatus>? scopes}) =>
    DtcScan(
      statuses: statuses,
      successfulScopes:
          scopes ??
          {DtcStatus.confirmed, DtcStatus.pending, DtcStatus.permanent},
    );

Future<Set<String>> observe(DtcAlertState state, DtcScan value) =>
    state.observe(value, {
      for (final code in value.codes) code: DtcCatalog.lookup(code),
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(DtcCatalog.load);

  test('all 1387 PDF entries preserve exact metadata and DRIVE classifications', () async {
    final json = jsonDecode(
      await rootBundle.loadString('assets/diagnostics/dtc_reference.json'),
    ) as Map;
    final rows = (json['entries'] as List).cast<Map>();
    expect(DtcCatalog.entryCount, 1387);
    expect(rows.map((r) => r['code']).toSet(), hasLength(1387));
    expect(
      {
        for (final letter in ['P', 'B', 'C', 'U'])
          letter: rows
              .where((r) => (r['code'] as String).startsWith(letter))
              .length,
      },
      {'P': 1185, 'B': 12, 'C': 41, 'U': 149},
    );
    expect(rows.where((r) => r['drive'] == 'No'), hasLength(58));
    for (final row in rows) {
      final definition = DtcCatalog.lookup(row['code'] as String);
      expect(definition.description, row['technicalDescription']);
      expect(definition.explanation, isNotEmpty);
      expect(definition.systemCategory, row['affectedSystem']);
      expect(definition.referenceSeverity, row['severity']);
      expect(definition.drive, row['drive']);
      expect(definition.severe, row['drive'] == 'No');
    }
    expect(
      DtcCatalog.lookup('P0011').description,
      'A Camshaft Position Timing Over-Advanced or System Performance (Bank 1)',
    );
    expect(
      DtcCatalog.lookup('P0128').description,
      'Coolant Thermostat (Coolant Temperature Below Thermostat Regulating Temperature)',
    );
    expect(
      DtcCatalog.lookup('U0199').description,
      'Lost Communication With Door Control Module A (Driver)',
    );
    expect(DtcCatalog.lookup('P0121').referenceSeverity, 'High');
    expect(DtcCatalog.lookup('P0121').severe, isTrue);
    expect(DtcCatalog.lookup('B0051').referenceSeverity, 'Critical');
    expect(DtcCatalog.lookup('B0051').severe, isFalse);
  });

  test(
    'exact code matching, manufacturer labels, unknowns and empty sentinel',
    () async {
      expect(DtcCatalog.lookup(' p1259 ').manufacturerSpecific, isTrue);
      expect(DtcCatalog.lookup('P1259').description, contains('Honda'));
      for (final code in [
        'P125',
        'P12590',
        'P1999',
        'B1FFF',
        'C1FFF',
        'U1FFF',
      ]) {
        final fault = DtcCatalog.lookup(code);
        expect(fault.severe, isFalse);
        expect(
          fault.advice,
          contains('severity and driving safety are undetermined'),
        );
      }
      final repo = TelemetryRepository(MemoryRecordStore());
      final saved = await repo.saveDtcs(1, 'car', [
        'P0000',
        ' p0000 ',
      ], DateTime.utc(2026));
      expect(saved.codes, isEmpty);
      expect(saved.definitions, isEmpty);
      expect(ObdParser.dtcs('43 01 00 00', can: true), isEmpty);
    },
  );

  test('vehicle definitions take precedence without overriding document driving classes', () async {
    final store = MemoryRecordStore();
    final repo = TelemetryRepository(store);
    await store.put(1, 'dtcProtocol', 'generic', {
      'code': 'P0121',
      'description': 'Generic workshop definition',
      'severity': 'low',
    });
    await store.put(1, 'dtcProtocol', 'specific', {
      'code': 'P0121',
      'vehicleId': 'car',
      'description': 'Vehicle-specific definition',
      'severity': 'low',
    });
    await store.put(1, 'dtcProtocol', 'unlisted', {
      'code': 'P1999',
      'description': 'Verified workshop description',
      'severity': 'critical',
    });
    final specific = await repo.definition(1, ' p0121 ', vehicleId: 'car');
    expect(specific.description, 'Vehicle-specific definition');
    expect(specific.severe, isTrue);
    expect(specific.systemCategory, 'Idle & speed');
    expect(
      (await repo.definition(1, 'P0121', vehicleId: 'other')).description,
      'Generic workshop definition',
    );
    final unlisted = await repo.definition(1, 'P1999', vehicleId: 'car');
    expect(unlisted.description, 'Verified workshop description');
    expect(unlisted.severe, isFalse);
    expect(unlisted.drive, 'Undetermined');
  });

  test(
    'historical metadata is enriched without rewriting detection data',
    () async {
      final store = MemoryRecordStore();
      final original = {
        'id': 'old',
        'vehicleId': 'car',
        'codes': ['P0300', 'P0000'],
        'timestamp': '2025-01-01T00:00:00.000Z',
      };
      await store.put(1, 'dtc', 'old', original, vehicleId: 'car');
      final history = await TelemetryRepository(store).faultHistory(1, 'car');
      expect(history.single.definitions.single.drive, 'No');
      expect(history.single.statusFor('P0300'), {DtcStatus.unknown});
      expect(await store.list(1, 'dtc', vehicleId: 'car'), [original]);
    },
  );

  test(
    'pending and permanent-only faults cannot alarm; confirmation can',
    () async {
      final state = DtcAlertState(MemoryRecordStore(), 1, 'car');
      expect(
        await observe(
          state,
          scan({
            'P0217': {DtcStatus.pending},
            'P0524': {DtcStatus.permanent},
          }),
        ),
        isEmpty,
      );
      expect(state.presented, isEmpty);
      expect(
        await observe(
          state,
          scan({
            'P0217': {DtcStatus.confirmed, DtcStatus.pending},
            'P0524': {DtcStatus.permanent},
          }),
        ),
        {'P0217'},
      );
      expect(
        await observe(
          state,
          scan({
            'P0217': {DtcStatus.confirmed},
            'P0524': {DtcStatus.permanent, DtcStatus.confirmed},
          }),
        ),
        {'P0524'},
      );
      expect(state.presented.keys, containsAll(['P0217', 'P0524']));
    },
  );

  test(
    'acknowledgement persists across restart, reconnect and vehicle boundaries',
    () async {
      final store = MemoryRecordStore();
      var state = DtcAlertState(store, 1, 'car');
      final fault = scan({
        'P0217': {DtcStatus.confirmed},
      });
      await observe(state, fault);
      await state.acknowledge(Map.of(state.presented));
      state = DtcAlertState(store, 1, 'car');
      await state.load();
      expect(await observe(state, fault), isEmpty);
      expect(state.presented, isEmpty);
      expect(await observe(DtcAlertState(store, 1, 'other'), fault), {'P0217'});
      expect(await observe(DtcAlertState(store, 2, 'car'), fault), {'P0217'});
      await observe(state, scan({}));
      expect(await observe(state, fault), {'P0217'});
      expect(state.presented['P0217'], 2);
    },
  );

  test('failed/incomplete scans and retained permanent status cannot rearm acknowledgement', () async {
    final state = DtcAlertState(MemoryRecordStore(), 1, 'car');
    final fault = scan({
      'P0217': {DtcStatus.confirmed, DtcStatus.permanent},
    });
    await observe(state, fault);
    await state.acknowledge(Map.of(state.presented));
    await observe(state, scan({}, scopes: {}));
    await observe(state, scan({}, scopes: {DtcStatus.confirmed}));
    expect(await observe(state, fault), isEmpty);
    await observe(
      state,
      scan({
        'P0217': {DtcStatus.permanent},
      }),
    );
    expect(await observe(state, fault), isEmpty);
    await observe(state, scan({}));
    expect(await observe(state, fault), {'P0217'});
  });

  test('an alert stays active until acknowledgement and stale dialog cannot silence a new fault', () async {
    final state = DtcAlertState(MemoryRecordStore(), 1, 'car');
    await observe(
      state,
      scan({
        'P0217': {DtcStatus.confirmed},
      }),
    );
    final shown = Map<String, int>.of(state.presented);
    await observe(
      state,
      scan({
        'P0217': {DtcStatus.confirmed},
        'P0524': {DtcStatus.confirmed},
      }),
    );
    await state.acknowledge(shown);
    expect(state.presented.keys, ['P0524']);
    await observe(state, scan({}));
    expect(state.presented.keys, ['P0524']);
    await state.acknowledge(Map.of(state.presented));
    expect(state.presented, isEmpty);
    await observe(
      state,
      scan({
        'P0217': {DtcStatus.confirmed},
      }),
    );
    await state.acknowledge(shown);
    expect(state.presented['P0217'], 2);
  });

  test('Mode 03/07/0A retain all categories and statuses; partial failures are explicit', () async {
    final transport = MockScanner({
      ...initialization(),
      '03': '43 02 02 17 C1 00',
      '07': '47 02 02 17 80 81',
      '0A': '4A 01 40 35',
    });
    final channel = ElmChannel(transport);
    final session = ObdSession(channel);
    await session.initialize();
    final result = await session.retrieveDtcScan();
    expect(result.codes, ['B0081', 'C0035', 'P0217', 'U0100']);
    expect(result.statuses['P0217'], {DtcStatus.confirmed, DtcStatus.pending});
    expect(result.statuses['C0035'], {DtcStatus.permanent});
    transport.responses['07'] = 'NO DATA';
    final partial = await session.retrieveDtcScan();
    expect(partial.successfulScopes.contains(DtcStatus.pending), isFalse);
    expect(partial.limitations.single, contains('pending'));
    expect(partial.statuses['P0217'], {DtcStatus.confirmed});
    channel.dispose();
    await transport.dispose();
  });

  test('stationary background worker uses one persistent alert and only acknowledgement cancels', () async {
    final store = MemoryRecordStore();
    final transport = MockScanner({
      ...initialization(),
      '03': '43 02 02 17 05 24',
    });
    final alarms = <String>[];
    var cancellations = 0;
    final monitor = DiagnosticsMonitor(
      telemetry: TelemetryRepository(store),
      transport: transport,
      backgroundWorker: true,
      cancelAlarm: () async {
        cancellations++;
      },
      onAlert: (title, body, {bool severe = false}) async {
        if (severe) alarms.add(body);
      },
    );
    await monitor.bind(
      ownerId: 1,
      vehicleId: 'car',
      scannerAddress: 'mock',
      scannerName: 'scanner',
    );
    await monitor.connectSaved();
    await monitor.retrieveDtcs();
    await monitor.retrieveDtcs();
    expect(alarms, hasLength(1));
    expect(alarms.single, contains('If stationary, avoid driving'));
    expect(alarms.single, isNot(contains('P0217')));
    expect(
      monitor.presentedCriticalFaults.keys,
      containsAll(['P0217', 'P0524']),
    );
    monitor.didChangeAppLifecycleState(AppLifecycleState.paused);
    monitor.didChangeAppLifecycleState(AppLifecycleState.inactive);
    await monitor.disconnect();
    expect(cancellations, 0);
    expect(monitor.severeFault, isTrue);
    await monitor.acknowledgeFault();
    expect(cancellations, 1);
    await monitor.connectSaved();
    await monitor.retrieveDtcs();
    expect(alarms, hasLength(1));
    transport.responses['03'] = 'NO DATA';
    await monitor.retrieveDtcs();
    transport.responses['03'] = '43 02 02 17 05 24';
    await monitor.retrieveDtcs();
    expect(alarms, hasLength(1));
    transport.responses['03'] = '43 00';
    await monitor.retrieveDtcs();
    transport.responses['03'] = '43 02 02 17 05 24';
    await monitor.retrieveDtcs();
    expect(alarms, hasLength(2));
    await monitor.acknowledgeFault();
    await monitor.unbind();
    monitor.dispose();
  });

  test('emergency prompts are suppressed only by active emergency appointments for this vehicle', () {
    final time = DateTime.utc(2026);
    Booking booking(
      BookingStatus status, {
      String vehicle = 'car',
      bool emergency = true,
    }) => Booking(
      id: 'appointment',
      workshopName: 'Workshop',
      customerSnapshot: const {},
      vehicleSnapshot: const {},
      vehicleId: vehicle,
      scheduledAt: time,
      createdAt: time,
      updatedAt: time,
      status: status,
      emergency: emergency,
    );
    for (final status in [
      BookingStatus.pending,
      BookingStatus.approved,
      BookingStatus.inProgress,
      BookingStatus.onHold,
    ]) {
      expect(hasActiveEmergencyAppointment([booking(status)], 'car'), isTrue);
    }
    for (final status in [
      BookingStatus.draft,
      BookingStatus.denied,
      BookingStatus.completed,
      BookingStatus.cancelled,
    ]) {
      expect(hasActiveEmergencyAppointment([booking(status)], 'car'), isFalse);
    }
    expect(
      hasActiveEmergencyAppointment([
        booking(BookingStatus.pending, vehicle: 'other'),
      ], 'car'),
      isFalse,
    );
    expect(
      hasActiveEmergencyAppointment([
        booking(BookingStatus.pending, emergency: false),
      ], 'car'),
      isFalse,
    );
  });
}
