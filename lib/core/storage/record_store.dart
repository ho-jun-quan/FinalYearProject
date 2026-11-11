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

/// A local edit and its upload intent must survive (or roll back) together.
abstract interface class AtomicRecordStore {
  Future<void> apply(List<RecordChange> changes);
}

class RecordChange {
  const RecordChange.put(
    this.ownerId,
    this.kind,
    this.id,
    this.data, {
    this.vehicleId,
  }) : cascade = false;
  const RecordChange.remove(this.ownerId, this.kind, this.id)
    : data = null,
      vehicleId = null,
      cascade = false;
  const RecordChange.removeVehicle(this.ownerId, this.id)
    : kind = 'vehicle',
      data = null,
      vehicleId = null,
      cascade = true;
  final int ownerId;
  final String kind;
  final String id;
  final String? vehicleId;
  final Map<String, Object?>? data;
  final bool cascade;
}

Future<void> applyRecordChanges(
  RecordStore store,
  List<RecordChange> changes,
) async {
  if (store is AtomicRecordStore) {
    await (store as AtomicRecordStore).apply(changes);
    return;
  }
  for (final change in changes) {
    if (change.cascade) {
      await store.removeVehicle(change.ownerId, change.id);
    } else if (change.data == null) {
      await store.remove(change.ownerId, change.kind, change.id);
    } else {
      await store.put(
        change.ownerId,
        change.kind,
        change.id,
        change.data!,
        vehicleId: change.vehicleId,
      );
    }
  }
}

/// Feature repositories own payload typing; SQL always enforces account scope.
class SqliteRecordStore implements RecordStore, AtomicRecordStore {
  SqliteRecordStore(this.localDatabase);
  final LocalDatabase localDatabase;

  @override
  Future<void> apply(List<RecordChange> changes) async {
    final db = await localDatabase.database;
    await db.transaction((tx) async {
      for (final change in changes) {
        if (change.cascade) {
          await tx.delete(
            'records',
            where: 'owner_id = ? AND (vehicle_id = ? OR (kind = ? AND id = ?))',
            whereArgs: [change.ownerId, change.id, 'vehicle', change.id],
          );
        } else if (change.data == null) {
          await tx.delete(
            'records',
            where: 'owner_id = ? AND kind = ? AND id = ?',
            whereArgs: [change.ownerId, change.kind, change.id],
          );
        } else {
          await tx.insert('records', {
            'owner_id': change.ownerId,
            'kind': change.kind,
            'id': change.id,
            'vehicle_id': change.vehicleId,
            'data': jsonEncode({...change.data!, 'id': change.id}),
            'updated_at': DateTime.now().toUtc().millisecondsSinceEpoch,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
    });
  }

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
