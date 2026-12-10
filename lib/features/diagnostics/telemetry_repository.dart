import '../../core/storage/record_store.dart';
import '../../obd/obd_session.dart';
import '../../obd/dtc_scan.dart';
import 'dtc_catalog.dart';

class TelemetrySample {
  const TelemetrySample({
    required this.id,
    required this.vehicleId,
    required this.metric,
    required this.value,
    required this.unit,
    required this.timestamp,
  });
  final String id;
  final String vehicleId;
  final String metric;
  final double value;
  final String unit;
  final DateTime timestamp;
  Map<String, Object?> toMap() => {
    'id': id,
    'vehicleId': vehicleId,
    'metric': metric,
    'value': value,
    'unit': unit,
    'timestamp': timestamp.toUtc().toIso8601String(),
  };
  factory TelemetrySample.fromMap(Map<String, Object?> row) => TelemetrySample(
    id: row['id']! as String,
    vehicleId: row['vehicleId']! as String,
    metric: row['metric']! as String,
    value: (row['value']! as num).toDouble(),
    unit: row['unit']! as String,
    timestamp: DateTime.parse(row['timestamp']! as String),
  );
}

class FaultSnapshot {
  const FaultSnapshot({
    required this.id,
    required this.vehicleId,
    required this.codes,
    required this.timestamp,
    this.protocolDefinitions = const [],
    this.statuses = const {},
    this.successfulScopes = const {},
  });
  final String id;
  final String vehicleId;
  final List<String> codes;
  final DateTime timestamp;
  final List<DtcDefinition> protocolDefinitions;
  final Map<String, Set<DtcStatus>> statuses;
  final Set<DtcStatus> successfulScopes;
  Set<DtcStatus> statusFor(String code) =>
      statuses[code] ?? {DtcStatus.unknown};
  List<DtcDefinition> get definitions =>
      codes
          .where((code) => code != 'P0000')
          .map(
            (code) =>
                protocolDefinitions.where((d) => d.code == code).firstOrNull ??
                DtcCatalog.lookup(code),
          )
          .toList()
        ..sort((a, b) => (b.severe ? 1 : 0).compareTo(a.severe ? 1 : 0));
  bool get severe => definitions.any(
    (definition) =>
        definition.severe &&
        statusFor(definition.code).contains(DtcStatus.confirmed),
  );
  Map<String, Object?> toMap() => {
    'id': id,
    'vehicleId': vehicleId,
    'codes': codes,
    'timestamp': timestamp.toUtc().toIso8601String(),
    'statuses': statuses.map(
      (code, values) => MapEntry(code, values.map((s) => s.name).toList()),
    ),
    'successfulScopes': successfulScopes.map((s) => s.name).toList(),
  };
  factory FaultSnapshot.fromMap(Map<String, Object?> row) => FaultSnapshot(
    id: row['id']! as String,
    vehicleId: row['vehicleId']! as String,
    codes: (row['codes']! as List).cast<String>(),
    timestamp: DateTime.parse(row['timestamp']! as String),
    statuses: (row['statuses'] as Map? ?? {}).map(
      (code, values) => MapEntry(
        code as String,
        (values as List)
            .map((s) => DtcStatus.values.byName(s as String))
            .toSet(),
      ),
    ),
    successfulScopes: (row['successfulScopes'] as List? ?? [])
        .map((s) => DtcStatus.values.byName(s as String))
        .toSet(),
  );
}

abstract interface class TelemetryDataSource {
  Future<List<TelemetrySample>> samples(
    int ownerId,
    String vehicleId, {
    int limit = 240,
  });
  Future<List<FaultSnapshot>> faultHistory(int ownerId, String vehicleId);
  Future<FaultSnapshot?> latestFaults(int ownerId, String vehicleId);
}

/// Only successful supported ECU values are saved. Mileage remains manual.
class TelemetryRepository implements TelemetryDataSource {
  TelemetryRepository(this.store);
  final RecordStore store;
  Future<FaultSnapshot?> latestScan(int ownerId, String vehicleId) async {
    final history = await faultHistory(ownerId, vehicleId);
    if (history.isEmpty) return null;
    final latest = history.first;
    final statuses = <String, Set<DtcStatus>>{
      for (final entry in latest.statuses.entries)
        entry.key: Set.of(entry.value),
    };
    for (final scope in DtcStatus.values) {
      if (scope == DtcStatus.unknown ||
          latest.successfulScopes.contains(scope)) {
        continue;
      }
      final previous = history
          .where((s) => s.successfulScopes.contains(scope))
          .firstOrNull;
      if (previous == null) continue;
      for (final code in previous.codes.where(
        (c) => previous.statusFor(c).contains(scope),
      )) {
        statuses.putIfAbsent(code, () => {}).add(scope);
      }
    }
    return FaultSnapshot(
      id: latest.id,
      vehicleId: latest.vehicleId,
      codes: ({...latest.codes, ...statuses.keys}.toList()..sort()),
      timestamp: latest.timestamp,
      protocolDefinitions: latest.protocolDefinitions,
      statuses: statuses,
      successfulScopes: latest.successfulScopes,
    );
  }

  Future<List<DtcDefinition>> protocols(
    int ownerId, {
    String? vehicleId,
  }) async {
    await DtcCatalog.load();
    final vehicles = vehicleId == null
        ? <Map<String, Object?>>[]
        : await store.list(ownerId, 'vehicle');
    final vehicle = vehicles.where((v) => v['id'] == vehicleId).firstOrNull;
    final rows =
        (await store.list(ownerId, 'dtcProtocol'))
            .where(
              (row) =>
                  (row['vehicleId'] == null || row['vehicleId'] == vehicleId) &&
                  (row['make'] == null || row['make'] == vehicle?['make']) &&
                  (row['model'] == null || row['model'] == vehicle?['model']),
            )
            .toList()
          ..sort(
            (a, b) =>
                (b['vehicleId'] != null
                        ? 3
                        : b['model'] != null
                        ? 2
                        : b['make'] != null
                        ? 1
                        : 0)
                    .compareTo(
                      a['vehicleId'] != null
                          ? 3
                          : a['model'] != null
                          ? 2
                          : a['make'] != null
                          ? 1
                          : 0,
                    ),
          );
    return rows
        .where(
          (row) =>
              row['code'] is String &&
              DtcCatalog.isValidCode(row['code'] as String),
        )
        .map(DtcDefinition.fromProtocol)
        .toList();
  }

  Future<DtcDefinition> definition(
    int ownerId,
    String code, {
    String? vehicleId,
  }) async =>
      (await protocols(
        ownerId,
        vehicleId: vehicleId,
      )).where((d) => d.code == code.trim().toUpperCase()).firstOrNull ??
      DtcCatalog.lookup(code);
  Future<bool> saveReading(
    int ownerId,
    String vehicleId,
    String metric,
    ObdReading reading,
  ) async {
    final value = reading.value;
    if (value == null ||
        !value.isFinite ||
        reading.error != null ||
        reading.failure != null ||
        reading.unsupported ||
        reading.supportUnknown) {
      return false;
    }
    final id =
        '$vehicleId:$metric:${reading.timestamp.toUtc().microsecondsSinceEpoch}';
    final sample = TelemetrySample(
      id: id,
      vehicleId: vehicleId,
      metric: metric,
      value: value,
      unit: reading.unit,
      timestamp: reading.timestamp,
    );
    await store.put(
      ownerId,
      'telemetry',
      id,
      sample.toMap(),
      vehicleId: vehicleId,
    );
    return true;
  }

  Future<FaultSnapshot> saveDtcs(
    int ownerId,
    String vehicleId,
    List<String> codes,
    DateTime timestamp, {
    DtcScan? scan,
  }) async {
    final normalized =
        codes
            .map((code) => code.toUpperCase().trim())
            .where((code) => code != 'P0000')
            .toSet()
            .toList()
          ..sort();
    if (normalized.any((code) => !DtcCatalog.isValidCode(code))) {
      throw ArgumentError('Cannot persist malformed DTCs.');
    }
    final snapshot = FaultSnapshot(
      id: '$vehicleId:${timestamp.toUtc().microsecondsSinceEpoch}',
      vehicleId: vehicleId,
      codes: List.unmodifiable(normalized),
      timestamp: timestamp,
      protocolDefinitions: await protocols(ownerId, vehicleId: vehicleId),
      statuses:
          scan?.statuses ??
          {
            for (final code in normalized) code: {DtcStatus.unknown},
          },
      successfulScopes: scan?.successfulScopes ?? {},
    );
    await store.put(
      ownerId,
      'dtc',
      snapshot.id,
      snapshot.toMap(),
      vehicleId: vehicleId,
    );
    // Status evidence stays device-local even when an older cloud schema
    // round-trips only codes and timestamps. Historical detections are intact.
    await store.put(ownerId, 'dtcScanStatus', snapshot.id, {
      'statuses': snapshot.toMap()['statuses'],
      'successfulScopes': snapshot.toMap()['successfulScopes'],
    }, vehicleId: vehicleId);
    return snapshot;
  }

  @override
  Future<List<TelemetrySample>> samples(
    int ownerId,
    String vehicleId, {
    int limit = 240,
  }) async {
    final values =
        (await store.list(
            ownerId,
            'telemetry',
            vehicleId: vehicleId,
          )).map(TelemetrySample.fromMap).toList()
          ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return values.take(limit).toList();
  }

  @override
  Future<List<FaultSnapshot>> faultHistory(
    int ownerId,
    String vehicleId,
  ) async {
    final catalog = await protocols(ownerId, vehicleId: vehicleId);
    final statusRows = {
      for (final row in await store.list(
        ownerId,
        'dtcScanStatus',
        vehicleId: vehicleId,
      ))
        row['id']: row,
    };
    final values = (await store.list(ownerId, 'dtc', vehicleId: vehicleId)).map(
      (row) {
        final evidence = statusRows[row['id']];
        final fault = FaultSnapshot.fromMap({
          ...row,
          if (evidence != null) ...{
            'statuses': evidence['statuses'],
            'successfulScopes': evidence['successfulScopes'],
          },
        });
        return FaultSnapshot(
          id: fault.id,
          vehicleId: fault.vehicleId,
          codes: fault.codes,
          timestamp: fault.timestamp,
          protocolDefinitions: catalog,
          statuses: fault.statuses,
          successfulScopes: fault.successfulScopes,
        );
      },
    ).toList()..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return values;
  }

  @override
  Future<FaultSnapshot?> latestFaults(int ownerId, String vehicleId) async {
    final history = await faultHistory(ownerId, vehicleId);
    if (history.isEmpty) return null;
    final latest = history.first;
    final resolutions = await store.list(
      ownerId,
      'dtcResolution',
      vehicleId: vehicleId,
    );
    final codes = latest.codes
        .where(
          (code) => !resolutions.any(
            (r) =>
                r['code'] == code &&
                !latest.timestamp.isAfter(
                  DateTime.parse(r['faultTimestamp'] as String),
                ),
          ),
        )
        .toList();
    return FaultSnapshot(
      id: latest.id,
      vehicleId: latest.vehicleId,
      codes: codes,
      timestamp: latest.timestamp,
      protocolDefinitions: latest.protocolDefinitions,
      statuses: latest.statuses,
      successfulScopes: latest.successfulScopes,
    );
  }
}
