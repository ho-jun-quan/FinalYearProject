import '../../core/storage/record_store.dart';
import '../../obd/obd_session.dart';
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
  });
  final String id;
  final String vehicleId;
  final List<String> codes;
  final DateTime timestamp;
  final List<DtcDefinition> protocolDefinitions;
  List<DtcDefinition> get definitions => codes
      .map(
        (code) =>
            protocolDefinitions.where((d) => d.code == code).firstOrNull ??
            DtcCatalog.lookup(code),
      )
      .toList();
  bool get severe => definitions.any((definition) => definition.severe);
  Map<String, Object?> toMap() => {
    'id': id,
    'vehicleId': vehicleId,
    'codes': codes,
    'timestamp': timestamp.toUtc().toIso8601String(),
  };
  factory FaultSnapshot.fromMap(Map<String, Object?> row) => FaultSnapshot(
    id: row['id']! as String,
    vehicleId: row['vehicleId']! as String,
    codes: (row['codes']! as List).cast<String>(),
    timestamp: DateTime.parse(row['timestamp']! as String),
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
  Future<List<DtcDefinition>> protocols(int ownerId) async =>
      (await store.list(ownerId, 'dtcProtocol'))
          .where(
            (row) =>
                row['code'] is String &&
                DtcCatalog.isValidCode(row['code'] as String),
          )
          .map(DtcDefinition.fromProtocol)
          .toList();

  Future<DtcDefinition> definition(int ownerId, String code) async =>
      (await protocols(ownerId)).where((d) => d.code == code).firstOrNull ??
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
    DateTime timestamp,
  ) async {
    final normalized =
        codes.map((code) => code.toUpperCase().trim()).toSet().toList()..sort();
    if (normalized.any((code) => !DtcCatalog.isValidCode(code))) {
      throw ArgumentError('Cannot persist malformed DTCs.');
    }
    final snapshot = FaultSnapshot(
      id: '$vehicleId:${timestamp.toUtc().microsecondsSinceEpoch}',
      vehicleId: vehicleId,
      codes: List.unmodifiable(normalized),
      timestamp: timestamp,
      protocolDefinitions: await protocols(ownerId),
    );
    await store.put(
      ownerId,
      'dtc',
      snapshot.id,
      snapshot.toMap(),
      vehicleId: vehicleId,
    );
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
    final catalog = await protocols(ownerId);
    final values = (await store.list(ownerId, 'dtc', vehicleId: vehicleId)).map(
      (row) {
        final fault = FaultSnapshot.fromMap(row);
        return FaultSnapshot(
          id: fault.id,
          vehicleId: fault.vehicleId,
          codes: fault.codes,
          timestamp: fault.timestamp,
          protocolDefinitions: catalog,
        );
      },
    ).toList()..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return values;
  }

  @override
  Future<FaultSnapshot?> latestFaults(int ownerId, String vehicleId) async {
    final history = await faultHistory(ownerId, vehicleId);
    return history.isEmpty ? null : history.first;
  }
}
