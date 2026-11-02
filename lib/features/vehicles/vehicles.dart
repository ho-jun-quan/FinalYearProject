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

  /// User-entered odometer only. Unsupported OBD PIDs must not overwrite this.
  final int mileage;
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
    String? scannerAddress,
    String? scannerName,
    String? protocolId,
    bool clearScanner = false,
  }) => Vehicle(
    id: id,
    ownerId: ownerId,
    plate: plate ?? this.plate,
    make: make ?? this.make,
    model: model ?? this.model,
    year: year ?? this.year,
    mileage: mileage ?? this.mileage,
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
    'scannerAddress': scannerAddress,
    'scannerName': scannerName,
    'protocolId': protocolId,
  };
  factory Vehicle.fromJson(Map<String, Object?> json) => Vehicle(
    id: json['id'] as String,
    ownerId: (json['ownerId'] as num).toInt(),
    plate: json['plate'] as String,
    make: json['make'] as String,
    model: json['model'] as String,
    year: (json['year'] as num).toInt(),
    mileage: (json['mileage'] as num).toInt(),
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
  @override
  Future<List<Vehicle>> list(int ownerId) async =>
      (await store.list(ownerId, 'vehicle'))
          .map(Vehicle.fromJson)
          .where((vehicle) => vehicle.ownerId == ownerId)
          .toList();

  @override
  Future<void> save(int ownerId, Vehicle vehicle) async {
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
    final vehicles = await list(ownerId);
    final plate = vehicle.plate.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    for (final existing in vehicles) {
      if (existing.id != vehicle.id &&
          existing.plate.replaceAll(RegExp(r'\s+'), '').toUpperCase() ==
              plate) {
        throw ArgumentError('This license plate is already registered.');
      }
      if (existing.id == vehicle.id && vehicle.mileage < existing.mileage) {
        throw ArgumentError(
          'Mileage cannot decrease. Use the latest odometer reading.',
        );
      }
    }
    final normalized = vehicle.copyWith(
      plate: vehicle.plate.trim().toUpperCase(),
      make: vehicle.make.trim(),
      model: vehicle.model.trim(),
    );
    await store.put(
      ownerId,
      'vehicle',
      normalized.id,
      normalized.toJson(),
      vehicleId: normalized.id,
    );
  }

  @override
  Future<void> delete(int ownerId, String id) async {
    if (!(await list(ownerId)).any((vehicle) => vehicle.id == id)) {
      throw StateError('Vehicle not found in this account.');
    }
    await store.removeVehicle(ownerId, id);
  }
}
