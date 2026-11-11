import 'dart:convert';

import 'package:carcare_mobileapp/core/storage/record_store.dart';

class MemoryRecordStore implements RecordStore {
  final List<_StoredRecord> _records = [];
  Map<String, Object?> _clone(Map<String, Object?> value) =>
      Map<String, Object?>.from(jsonDecode(jsonEncode(value)) as Map);
  @override
  Future<List<Map<String, Object?>>> list(
    int ownerId,
    String kind, {
    String? vehicleId,
  }) async => _records
      .where(
        (row) =>
            row.ownerId == ownerId &&
            row.kind == kind &&
            (vehicleId == null || row.vehicleId == vehicleId),
      )
      .map((row) => _clone(row.data))
      .toList();
  @override
  Future<void> put(
    int ownerId,
    String kind,
    String id,
    Map<String, Object?> data, {
    String? vehicleId,
  }) async {
    await remove(ownerId, kind, id);
    _records.add(_StoredRecord(ownerId, kind, id, vehicleId, _clone({...data, 'id': id})));
  }

  @override
  Future<void> remove(int ownerId, String kind, String id) async {
    _records.removeWhere(
      (row) => row.ownerId == ownerId && row.kind == kind && row.id == id,
    );
  }

  @override
  Future<void> removeVehicle(int ownerId, String vehicleId) async {
    _records.removeWhere(
      (row) =>
          row.ownerId == ownerId &&
          (row.vehicleId == vehicleId ||
              row.kind == 'vehicle' && row.id == vehicleId),
    );
  }
}

class _StoredRecord {
  _StoredRecord(this.ownerId, this.kind, this.id, this.vehicleId, this.data);
  final int ownerId;
  final String kind;
  final String id;
  final String? vehicleId;
  final Map<String, Object?> data;
}
