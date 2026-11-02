import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'local_database.dart';

abstract interface class RecordStore {
  Future<List<Map<String, Object?>>> list(
    int ownerId,
    String kind, {
    String? vehicleId,
  });
  Future<void> put(
    int ownerId,
    String kind,
    String id,
    Map<String, Object?> data, {
    String? vehicleId,
  });
  Future<void> remove(int ownerId, String kind, String id);
  Future<void> removeVehicle(int ownerId, String vehicleId);
}

/// Feature repositories own payload typing; SQL always enforces account scope.
class SqliteRecordStore implements RecordStore {
  SqliteRecordStore(this.localDatabase);
  final LocalDatabase localDatabase;

  @override
  Future<List<Map<String, Object?>>> list(
    int ownerId,
    String kind, {
    String? vehicleId,
  }) async {
    final db = await localDatabase.database;
    final rows = await db.query(
      'records',
      columns: ['id', 'data'],
      where:
          'owner_id = ? AND kind = ?${vehicleId == null ? '' : ' AND vehicle_id = ?'}',
      whereArgs: [ownerId, kind, ?vehicleId],
      orderBy: 'updated_at DESC, id',
    );
    return rows.map((row) {
      final decoded =
          jsonDecode(row['data']! as String) as Map<String, dynamic>;
      return <String, Object?>{...decoded, 'id': row['id']};
    }).toList();
  }

  @override
  Future<void> put(
    int ownerId,
    String kind,
    String id,
    Map<String, Object?> data, {
    String? vehicleId,
  }) async {
    if (kind.trim().isEmpty || id.trim().isEmpty) {
      throw ArgumentError('Record kind and ID are required.');
    }
    final db = await localDatabase.database;
    await db.insert('records', {
      'owner_id': ownerId,
      'kind': kind,
      'id': id,
      'vehicle_id': vehicleId,
      'data': jsonEncode({...data, 'id': id}),
      'updated_at': DateTime.now().toUtc().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  @override
  Future<void> remove(int ownerId, String kind, String id) async {
    final db = await localDatabase.database;
    await db.delete(
      'records',
      where: 'owner_id = ? AND kind = ? AND id = ?',
      whereArgs: [ownerId, kind, id],
    );
  }

  @override
  Future<void> removeVehicle(int ownerId, String vehicleId) async {
    final db = await localDatabase.database;
    await db.delete(
      'records',
      where: 'owner_id = ? AND (vehicle_id = ? OR (kind = ? AND id = ?))',
      whereArgs: [ownerId, vehicleId, 'vehicle', vehicleId],
    );
  }
}
