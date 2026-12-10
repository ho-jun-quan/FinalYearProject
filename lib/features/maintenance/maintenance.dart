import 'dart:math' as math;

import '../../core/storage/record_store.dart';
import '../vehicles/vehicles.dart';

class IntervalStatus {
  const IntervalStatus({
    required this.progress,
    required this.due,
    required this.dueSoon,
    required this.remainingKm,
    required this.remainingDays,
  });
  final double progress;
  final bool due;
  final bool dueSoon;
  final int remainingKm;
  final int remainingDays;
  String get label => due
      ? 'Service due'
      : dueSoon
      ? 'Due soon'
      : 'On track';
}

class MaintenanceInterval {
  const MaintenanceInterval({
    required this.id,
    required this.vehicleId,
    required this.name,
    required this.kmInterval,
    required this.daysInterval,
    required this.baselineMileage,
    required this.baselineDate,
    this.remarks = '',
  });
  factory MaintenanceInterval.create({
    required String vehicleId,
    required String name,
    required int kmInterval,
    required int daysInterval,
    required int baselineMileage,
    required DateTime baselineDate,
    String remarks = '',
  }) => MaintenanceInterval(
    id: newRecordId(),
    vehicleId: vehicleId,
    name: name,
    kmInterval: kmInterval,
    daysInterval: daysInterval,
    baselineMileage: baselineMileage,
    baselineDate: baselineDate,
    remarks: remarks,
  );

  final String id;
  final String vehicleId;
  final String name;

  /// Zero disables the respective threshold; at least one must be positive.
  final int kmInterval;
  final int daysInterval;
  final int baselineMileage;
  final DateTime baselineDate;
  final String remarks;

  IntervalStatus status(int mileage, {DateTime? now}) {
    final instant = now ?? DateTime.now();
    final elapsedDays = math.max(
      0,
      instant.toUtc().difference(baselineDate.toUtc()).inDays,
    );
    final elapsedKm = math.max(0, mileage - baselineMileage);
    final kmProgress = kmInterval > 0 ? elapsedKm / kmInterval : 0.0;
    final dayProgress = daysInterval > 0 ? elapsedDays / daysInterval : 0.0;
    final raw = math.max(kmProgress, dayProgress);
    final remainingKm = kmInterval > 0
        ? math.max(0, kmInterval - elapsedKm)
        : 0;
    return IntervalStatus(
      progress: raw.clamp(0.0, 1.0).toDouble(),
      due: raw >= 1,
      // Warn at whichever is reached first: 5% of an enabled interval
      // remaining (distance or time), or 200 km before the mileage threshold.
      dueSoon:
          raw < 1 && (raw >= .95 || (kmInterval > 0 && remainingKm <= 200)),
      remainingKm: remainingKm,
      remainingDays: daysInterval > 0
          ? math.max(0, daysInterval - elapsedDays)
          : 0,
    );
  }

  MaintenanceInterval copyWith({
    String? name,
    int? kmInterval,
    int? daysInterval,
    int? baselineMileage,
    DateTime? baselineDate,
    String? remarks,
  }) => MaintenanceInterval(
    id: id,
    vehicleId: vehicleId,
    name: name ?? this.name,
    kmInterval: kmInterval ?? this.kmInterval,
    daysInterval: daysInterval ?? this.daysInterval,
    baselineMileage: baselineMileage ?? this.baselineMileage,
    baselineDate: baselineDate ?? this.baselineDate,
    remarks: remarks ?? this.remarks,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'vehicleId': vehicleId,
    'name': name,
    'kmInterval': kmInterval,
    'daysInterval': daysInterval,
    'baselineMileage': baselineMileage,
    'baselineDate': baselineDate.toIso8601String(),
    'remarks': remarks,
  };
  factory MaintenanceInterval.fromJson(Map<String, Object?> json) =>
      MaintenanceInterval(
        id: json['id'] as String,
        vehicleId: json['vehicleId'] as String,
        name: json['name'] as String,
        kmInterval: (json['kmInterval'] as num).toInt(),
        daysInterval: (json['daysInterval'] as num).toInt(),
        baselineMileage: (json['baselineMileage'] as num).toInt(),
        baselineDate: DateTime.parse(json['baselineDate'] as String).toLocal(),
        remarks: json['remarks'] as String? ?? '',
      );
}

class ServiceRecord {
  const ServiceRecord({
    required this.id,
    required this.vehicleId,
    required this.intervalId,
    required this.name,
    required this.mileage,
    required this.performedAt,
    this.notes = '',
    this.remarks = '',
  });
  final String id;
  final String vehicleId;
  final String intervalId;
  final String name;
  final int mileage;
  final DateTime performedAt;
  final String notes;
  final String remarks;
  Map<String, Object?> toJson() => {
    'id': id,
    'vehicleId': vehicleId,
    'intervalId': intervalId,
    'name': name,
    'mileage': mileage,
    'performedAt': performedAt.toIso8601String(),
    'notes': notes,
    'remarks': remarks,
  };
  factory ServiceRecord.fromJson(Map<String, Object?> json) => ServiceRecord(
    id: json['id'] as String,
    vehicleId: json['vehicleId'] as String,
    intervalId: json['intervalId'] as String,
    name: json['name'] as String,
    mileage: (json['mileage'] as num).toInt(),
    performedAt: DateTime.parse(json['performedAt'] as String).toLocal(),
    notes: json['notes'] as String? ?? '',
    remarks: json['remarks'] as String? ?? '',
  );
}

abstract interface class MaintenanceRepository {
  Future<List<MaintenanceInterval>> list(int ownerId, String vehicleId);
  Future<void> save(int ownerId, MaintenanceInterval interval);
  Future<void> delete(int ownerId, MaintenanceInterval interval);
  Future<MaintenanceInterval> reset(
    int ownerId,
    MaintenanceInterval interval, {
    required int mileage,
    DateTime? at,
    String notes = '',
    int? kmInterval,
    int? daysInterval,
  });
  Future<List<ServiceRecord>> history(int ownerId, String vehicleId);
}

class LocalMaintenanceRepository implements MaintenanceRepository {
  LocalMaintenanceRepository(this.store);
  final RecordStore store;

  Future<void> _checkVehicle(int ownerId, String vehicleId) async {
    if (!(await LocalVehicleRepository(store).list(ownerId))
        .any((vehicle) => vehicle.id == vehicleId)) {
      throw StateError('Select a vehicle belonging to this account.');
    }
  }

  @override
  Future<List<MaintenanceInterval>> list(int ownerId, String vehicleId) async {
    await _checkVehicle(ownerId, vehicleId);
    return (await store.list(
      ownerId,
      'interval',
      vehicleId: vehicleId,
    )).map(MaintenanceInterval.fromJson).toList();
  }

  Future<void> _validate(int ownerId, MaintenanceInterval interval) async {
    await _checkVehicle(ownerId, interval.vehicleId);
    if (interval.name.trim().isEmpty ||
        interval.kmInterval < 0 ||
        interval.daysInterval < 0 ||
        interval.baselineMileage < 0 ||
        (interval.kmInterval == 0 && interval.daysInterval == 0)) {
      throw ArgumentError(
        'Enter a name and at least one positive service threshold.',
      );
    }
    if (interval.baselineDate.isAfter(DateTime.now())) {
      throw ArgumentError('The last service date cannot be in the future.');
    }
    final vehicles = await LocalVehicleRepository(store).list(ownerId);
    final vehicle = vehicles.firstWhere(
      (item) => item.id == interval.vehicleId,
    );
    if (interval.baselineMileage > vehicle.mileage) {
      throw ArgumentError(
        'Last service mileage cannot exceed the current odometer.',
      );
    }
    if (interval.kmInterval > 2147483647 ||
        interval.daysInterval > 2147483647 ||
        interval.kmInterval + interval.daysInterval > 2147483647 ||
        interval.name.trim().length > 160 ||
        interval.remarks.length > 4000) {
      throw ArgumentError(
        'Service interval values exceed the supported limits.',
      );
    }
  }

  @override
  Future<void> save(int ownerId, MaintenanceInterval interval) async {
    await _validate(ownerId, interval);
    await store.put(
      ownerId,
      'interval',
      interval.id,
      interval.toJson(),
      vehicleId: interval.vehicleId,
    );
  }

  @override
  Future<void> delete(int ownerId, MaintenanceInterval interval) async {
    await _checkVehicle(ownerId, interval.vehicleId);
    await store.remove(ownerId, 'interval', interval.id);
  }

  @override
  Future<MaintenanceInterval> reset(
    int ownerId,
    MaintenanceInterval interval, {
    required int mileage,
    DateTime? at,
    String notes = '',
    int? kmInterval,
    int? daysInterval,
  }) async {
    final instant = at ?? DateTime.now();
    final saved = await list(ownerId, interval.vehicleId);
    final matches = saved.where((item) => item.id == interval.id).toList();
    if (matches.isEmpty) throw StateError('Service interval not found.');
    final current = matches.single;
    if (mileage < current.baselineMileage ||
        instant.isAfter(DateTime.now()) ||
        instant.isBefore(current.baselineDate)) {
      throw ArgumentError(
        'Service mileage and date must follow the previous service.',
      );
    }
    final vehicle = (await LocalVehicleRepository(store).list(ownerId))
        .firstWhere((item) => item.id == current.vehicleId);
    if (mileage > vehicle.mileage) {
      throw ArgumentError(
        'Update the vehicle odometer before recording this service.',
      );
    }
    final updated = current.copyWith(
      kmInterval: kmInterval,
      daysInterval: daysInterval,
      baselineMileage: mileage,
      baselineDate: instant,
    );
    await _validate(ownerId, updated);
    final record = ServiceRecord(
      id: newRecordId(),
      vehicleId: current.vehicleId,
      intervalId: current.id,
      name: current.name,
      mileage: mileage,
      performedAt: instant,
      notes: notes.trim(),
      remarks: current.remarks,
    );
    await applyRecordChanges(store, [
      RecordChange.put(
        ownerId,
        'interval',
        updated.id,
        updated.toJson(),
        vehicleId: current.vehicleId,
      ),
      RecordChange.put(
        ownerId,
        'serviceRecord',
        record.id,
        record.toJson(),
        vehicleId: current.vehicleId,
      ),
    ]);
    return updated;
  }

  Future<void> recordDerivedService(
    int ownerId,
    ServiceRecord record, {
    String? dtcCode,
    DateTime? faultTimestamp,
    bool ecuCleared = false,
  }) async {
    await _checkVehicle(ownerId, record.vehicleId);
    final vehicle = (await LocalVehicleRepository(store).list(ownerId))
        .firstWhere((v) => v.id == record.vehicleId);
    if (record.mileage < 0 ||
        record.mileage > vehicle.mileage ||
        record.performedAt.isAfter(DateTime.now()) ||
        record.name.trim().isEmpty ||
        record.name.length > 160 ||
        record.notes.length > 4000 ||
        record.remarks.length > 4000) {
      throw ArgumentError('Check the service mileage and date.');
    }
    if (dtcCode != null &&
        (faultTimestamp == null ||
            faultTimestamp.isAfter(record.performedAt) ||
            !RegExp(r'^[PCBU][0-3][0-9A-F]{3}$').hasMatch(dtcCode))) {
      throw ArgumentError('Select a valid recorded DTC.');
    }
    await applyRecordChanges(store, [
      RecordChange.put(
        ownerId,
        'serviceRecord',
        record.id,
        record.toJson(),
        vehicleId: record.vehicleId,
      ),
      if (dtcCode != null)
        RecordChange.put(ownerId, 'dtcResolution', record.id, {
          'id': record.id,
          'vehicleId': record.vehicleId,
          'code': dtcCode,
          'timestamp': record.performedAt.toUtc().toIso8601String(),
          'faultTimestamp': faultTimestamp!.toUtc().toIso8601String(),
          'ecuCleared': ecuCleared,
        }, vehicleId: record.vehicleId),
    ]);
  }

  @override
  Future<List<ServiceRecord>> history(int ownerId, String vehicleId) async {
    await _checkVehicle(ownerId, vehicleId);
    final records = (await store.list(
      ownerId,
      'serviceRecord',
      vehicleId: vehicleId,
    )).map(ServiceRecord.fromJson).toList();
    records.sort((a, b) => b.performedAt.compareTo(a.performedAt));
    return records;
  }
}
