import 'dart:math';

import '../../core/storage/record_store.dart';

String newRecordId() {
  final random = Random.secure();
  return '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${List.generate(12, (_) => random.nextInt(36).toRadixString(36)).join()}';
}

class Vehicle {
  const Vehicle({
    required this.id,
    required this.ownerId,
    required this.plate,
    required this.make,
    required this.model,
    required this.year,
    required this.mileage,
    this.mileageFractionKm = 0,
    this.mileageEstimated = false,
    this.odometerRevision = 0,
    this.scannerAddress,
    this.scannerName,
    this.protocolId,
  }) : _sourceMileage = null;

  const Vehicle._(
    this._sourceMileage, {
    required this.id,
    required this.ownerId,
    required this.plate,
    required this.make,
    required this.model,
    required this.year,
    required this.mileage,
    required this.mileageFractionKm,
    required this.mileageEstimated,
    required this.odometerRevision,
    this.scannerAddress,
    this.scannerName,
    this.protocolId,
  });

  factory Vehicle.create({
    required int ownerId,
    required String plate,
    required String make,
    required String model,
    required int year,
    required int mileage,
    String? scannerAddress,
    String? scannerName,
    String? protocolId,
  }) => Vehicle(
    id: newRecordId(),
    ownerId: ownerId,
    plate: plate.trim().toUpperCase(),
    make: make.trim(),
    model: model.trim(),
    year: year,
    mileage: mileage,
    scannerAddress: scannerAddress,
    scannerName: scannerName,
    protocolId: protocolId,
  );

  final String id;
  final int ownerId;
  final String plate;
  final String make;
  final String model;
  final int year;

  /// Whole kilometres from the last manual reading plus estimated distance.
  final int mileage;

  /// Retained separately so short trips are not lost through rounding.
  final double mileageFractionKm;
  final bool mileageEstimated;

  /// Changes when a manual reading replaces the estimation baseline.
  final int odometerRevision;
  final int? _sourceMileage;
  double get estimatedOdometerKm => mileage + mileageFractionKm;
  final String? scannerAddress;
  final String? scannerName;
  final String? protocolId;
  String get displayName => '$plate · $make $model';

  Vehicle copyWith({
    String? plate,
    String? make,
    String? model,
    int? year,
    int? mileage,
    double? mileageFractionKm,
    bool? mileageEstimated,
    int? odometerRevision,
    String? scannerAddress,
    String? scannerName,
    String? protocolId,
    bool clearScanner = false,
  }) => Vehicle._(
    _sourceMileage ?? this.mileage,
    id: id,
    ownerId: ownerId,
    plate: plate ?? this.plate,
    make: make ?? this.make,
    model: model ?? this.model,
    year: year ?? this.year,
    mileage: mileage ?? this.mileage,
    mileageFractionKm: mileageFractionKm ?? this.mileageFractionKm,
    mileageEstimated: mileageEstimated ?? this.mileageEstimated,
    odometerRevision: odometerRevision ?? this.odometerRevision,
    scannerAddress: clearScanner ? null : scannerAddress ?? this.scannerAddress,
    scannerName: clearScanner ? null : scannerName ?? this.scannerName,
    protocolId: protocolId ?? this.protocolId,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'ownerId': ownerId,
    'plate': plate,
    'make': make,
    'model': model,
    'year': year,
    'mileage': mileage,
    'mileageFractionKm': mileageFractionKm,
    'mileageEstimated': mileageEstimated,
    'odometerRevision': odometerRevision,
    'scannerAddress': scannerAddress,
    'scannerName': scannerName,
    'protocolId': protocolId,
  };
  factory Vehicle.fromJson(Map<String, Object?> json) => Vehicle._(
    (json['mileage'] as num).toInt(),
    id: json['id'] as String,
    ownerId: (json['ownerId'] as num).toInt(),
    plate: json['plate'] as String,
    make: json['make'] as String,
    model: json['model'] as String,
    year: (json['year'] as num).toInt(),
    mileage: (json['mileage'] as num).toInt(),
    mileageFractionKm: (json['mileageFractionKm'] as num?)?.toDouble() ?? 0,
    mileageEstimated: json['mileageEstimated'] as bool? ?? false,
    odometerRevision: (json['odometerRevision'] as num?)?.toInt() ?? 0,
    scannerAddress: json['scannerAddress'] as String?,
    scannerName: json['scannerName'] as String?,
    protocolId: json['protocolId'] as String?,
  );
}

abstract interface class VehicleRepository {
  Future<List<Vehicle>> list(int ownerId);
  Future<void> save(int ownerId, Vehicle vehicle);
  Future<void> delete(int ownerId, String id);
}

class LocalVehicleRepository implements VehicleRepository {
  LocalVehicleRepository(this.store);
  final RecordStore store;
  // Foreground monitoring and forms may hold distinct repository instances.
  // Serialize their read-modify-write operations for a shared store.
  static final _writeTails = Expando<Future<void>>();

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final previous = _writeTails[store] ?? Future<void>.value();
    final pending = previous.then((_) => operation());
    _writeTails[store] = pending.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return pending;
  }

  @override
  Future<List<Vehicle>> list(int ownerId) async =>
      (await store.list(ownerId, 'vehicle'))
          .map(Vehicle.fromJson)
          .where((vehicle) => vehicle.ownerId == ownerId)
          .toList();

  @override
  Future<void> save(int ownerId, Vehicle vehicle) => _serialize(() async {
    if (vehicle.ownerId != ownerId) {
      throw ArgumentError('This vehicle belongs to another account.');
    }
    if (vehicle.id.isEmpty ||
        vehicle.plate.trim().isEmpty ||
        vehicle.make.trim().isEmpty ||
        vehicle.model.trim().isEmpty) {
      throw ArgumentError('License plate, make and model are required.');
    }
    if (vehicle.year < 1886 || vehicle.year > DateTime.now().year + 1) {
      throw ArgumentError('Enter a valid vehicle year.');
    }
    if (vehicle.mileage < 0) throw ArgumentError('Mileage cannot be negative.');
    if (!vehicle.mileageFractionKm.isFinite ||
        vehicle.mileageFractionKm < 0 ||
        vehicle.mileageFractionKm >= 1 ||
        vehicle.odometerRevision < 0) {
      throw ArgumentError('Invalid odometer estimate.');
    }
    final vehicles = await list(ownerId);
    Vehicle? current;
    final plate = vehicle.plate.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    for (final existing in vehicles) {
      if (existing.id != vehicle.id &&
          existing.plate.replaceAll(RegExp(r'\s+'), '').toUpperCase() ==
              plate) {
        throw ArgumentError('This license plate is already registered.');
      }
      if (existing.id == vehicle.id) current = existing;
    }
    final mileageEdited =
        current != null &&
        vehicle.mileage != (vehicle._sourceMileage ?? current.mileage);
    if (current != null && mileageEdited) {
      if (vehicle.odometerRevision != current.odometerRevision) {
        throw StateError(
          'The odometer changed. Reload the vehicle and try again.',
        );
      }
      if (vehicle.mileage < current.mileage) {
        throw ArgumentError(
          'Mileage cannot decrease. Use the latest odometer reading.',
        );
      }
    }
    var normalized = vehicle.copyWith(
      plate: vehicle.plate.trim().toUpperCase(),
      make: vehicle.make.trim(),
      model: vehicle.model.trim(),
    );
    if (current != null) {
      // A form or scanner-setting save may have an older mileage snapshot.
      normalized = normalized.copyWith(
        mileage: mileageEdited ? vehicle.mileage : current.mileage,
        mileageFractionKm: mileageEdited ? 0 : current.mileageFractionKm,
        mileageEstimated: mileageEdited ? false : current.mileageEstimated,
        odometerRevision: current.odometerRevision + (mileageEdited ? 1 : 0),
      );
    }
    await _write(ownerId, normalized);
  });

  /// Adds only distance measured after the caller's manual-reading baseline.
  /// A correction invalidates queued samples carrying the old revision.
  Future<Vehicle?> addEstimatedDistance(
    int ownerId,
    String id,
    double distanceKm, {
    required int expectedOdometerRevision,
  }) => _serialize(() async {
    if (!distanceKm.isFinite || distanceKm < 0) {
      throw ArgumentError('Estimated distance must be finite and nonnegative.');
    }
    if (expectedOdometerRevision < 0) {
      throw ArgumentError('Invalid odometer revision.');
    }
    final current = await _requireVehicle(ownerId, id);
    if (current.odometerRevision != expectedOdometerRevision) return null;
    if (distanceKm == 0) return current;
    final accumulated = current.mileageFractionKm + distanceKm;
    if (!accumulated.isFinite ||
        current.mileage + accumulated > 9007199254740991) {
      throw ArgumentError('Estimated distance is too large.');
    }
    final wholeKm = accumulated.floor();
    final updated = current.copyWith(
      mileage: current.mileage + wholeKm,
      mileageFractionKm: accumulated - wholeKm,
      mileageEstimated: true,
    );
    await _write(ownerId, updated);
    return Vehicle.fromJson(updated.toJson());
  });

  /// An explicit correction may raise or lower the odometer. Start measuring
  /// from the new reading and discard any previous fractional estimate.
  Future<Vehicle> overrideMileage(int ownerId, String id, int mileage) =>
      _serialize(() async {
        if (mileage < 0) throw ArgumentError('Mileage cannot be negative.');
        final current = await _requireVehicle(ownerId, id);
        final updated = current.copyWith(
          mileage: mileage,
          mileageFractionKm: 0,
          mileageEstimated: false,
          odometerRevision: current.odometerRevision + 1,
        );
        await _write(ownerId, updated);
        return Vehicle.fromJson(updated.toJson());
      });

  Future<Vehicle> _requireVehicle(int ownerId, String id) async {
    final matches = (await list(ownerId)).where((vehicle) => vehicle.id == id);
    if (matches.isEmpty) throw StateError('Vehicle not found in this account.');
    return matches.first;
  }

  Future<void> _write(int ownerId, Vehicle vehicle) => store.put(
    ownerId,
    'vehicle',
    vehicle.id,
    vehicle.toJson(),
    vehicleId: vehicle.id,
  );

  @override
  Future<void> delete(int ownerId, String id) => _serialize(() async {
    if (!(await list(ownerId)).any((vehicle) => vehicle.id == id)) {
      throw StateError('Vehicle not found in this account.');
    }
    await store.removeVehicle(ownerId, id);
  });
}
