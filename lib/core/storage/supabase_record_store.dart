import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../features/auth/remote_account_session.dart';
import '../../features/auth/supabase_account_api.dart';
import 'local_database.dart';
import 'record_store.dart';

/// Repositories and the scanner share this store, so background mileage/fault
/// writes receive exactly the same durable synchronization as form edits.
class SupabaseRecordStore extends ChangeNotifier
    implements RecordStore, AtomicRecordStore {
  SupabaseRecordStore({
    required this.local,
    required this.session,
    this.autoSync = true,
  });
  final RecordStore local;
  final RemoteAccountSession session;
  final bool autoSync;
  final _random = Random.secure();
  static const _kinds = {
    'vehicle',
    'interval',
    'serviceRecord',
    'telemetry',
    'dtc',
    'dtcResolution',
  };
  static const _fields = <String, Set<String>>{
    'vehicle': {
      'id',
      'plate',
      'make',
      'model',
      'year',
      'mileage',
      'mileageFractionKm',
      'mileageEstimated',
      'odometerRevision',
    },
    'interval': {
      'id',
      'vehicleId',
      'name',
      'kmInterval',
      'daysInterval',
      'baselineMileage',
      'baselineDate',
      'remarks',
    },
    'serviceRecord': {
      'id',
      'vehicleId',
      'intervalId',
      'name',
      'mileage',
      'performedAt',
      'notes',
      'remarks',
    },
    'telemetry': {'id', 'vehicleId', 'metric', 'value', 'unit', 'timestamp'},
    'dtc': {'id', 'vehicleId', 'codes', 'timestamp'},
    'dtcResolution': {
      'id',
      'vehicleId',
      'code',
      'timestamp',
      'faultTimestamp',
      'ecuCleared',
    },
  };
  Future<void> _writes = Future<void>.value();
  Future<void>? _sync;
  int? _syncOwner;
  Timer? _timer;
  bool _closed = false;
  bool busy = false;
  int pendingCount = 0;
  String? error;
  DateTime? lastSyncedAt;
  Future<void> Function()? onSynchronized;
  bool Function()? canSync;

  String get status => canSync?.call() == false
      ? 'Recorded data will sync when background monitoring stops'
      : busy
      ? 'Syncing your vehicle records…'
      : error != null
      ? error!
      : pendingCount > 0
      ? '$pendingCount changes saved on this device, awaiting sync'
      : lastSyncedAt == null
      ? 'Ready to sync vehicle records'
      : 'Vehicle records are up to date';

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _writes.then((_) => action());
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  void _owner(int owner) {
    if (_closed || session.currentOwnerId != owner) {
      throw StateError('Your account session changed.');
    }
  }

  String _uuid() {
    final b = List.generate(16, (_) => _random.nextInt(256));
    b[6] = (b[6] & 15) | 64;
    b[8] = (b[8] & 63) | 128;
    final s = b.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}-${s.substring(16, 20)}-${s.substring(20)}';
  }

  String _key(
    String kind,
    String id,
    Map<String, Object?>? data,
    String vehicle,
  ) => kind == 'telemetry'
      ? '$kind:$vehicle:${data!['metric']}'
      : kind == 'dtc'
      ? '$kind:$vehicle'
      : '$kind:$id';

  Map<String, Object?> _copy(Map value) =>
      Map<String, Object?>.from(jsonDecode(jsonEncode(value)) as Map);

  Map<String, Object?> _payload(String kind, Map<String, Object?> data) => {
    for (final key in _fields[kind]!)
      if (data.containsKey(key))
        key:
            {'baselineDate', 'performedAt', 'timestamp'}.contains(key) &&
                data[key] is String
            ? DateTime.parse(data[key] as String).toUtc().toIso8601String()
            : data[key],
  };

  bool _same(
    String kind,
    Map<String, Object?> left,
    Map<String, Object?> right,
  ) {
    final a = _payload(kind, left), b = _payload(kind, right);
    if (kind == 'telemetry' || kind == 'dtc') {
      a.remove('id');
      b.remove('id');
    }
    bool equal(Object? x, Object? y) {
      if (x is Map && y is Map) {
        return x.length == y.length &&
            x.keys.every((key) => y.containsKey(key) && equal(x[key], y[key]));
      }
      if (x is List && y is List) {
        return x.length == y.length &&
            List.generate(x.length, (i) => equal(x[i], y[i])).every((v) => v);
      }
      return x == y;
    }

    return equal(a, b);
  }

  Future<Map<String, Object?>?> _find(
    int owner,
    String kind,
    String id,
  ) async =>
      (await local.list(owner, kind)).where((r) => r['id'] == id).firstOrNull;

  void _notify() {
    if (!_closed) notifyListeners();
  }

  void _schedule(int owner) {
    _notify();
    if (!autoSync || _closed || _timer?.isActive == true) return;
    _timer = Timer(const Duration(seconds: 5), () {
      if (session.currentOwnerId == owner && !_closed) {
        unawaited(synchronize(owner).catchError((Object _) {}));
      }
    });
  }

  Future<Map<String, Object?>> _mutation(
    int owner,
    String kind,
    String id,
    Map<String, Object?>? data,
    String vehicle, {
    bool deleted = false,
  }) async {
    final key = _key(kind, id, data, vehicle);
    final old = await _find(owner, 'syncMutation', key);
    final state = await _find(owner, 'syncVersion', key);
    return {
      'id': key,
      'requestId': _uuid(),
      'record': {
        'kind': kind,
        'id': id,
        'vehicleId': vehicle,
        'deleted': deleted,
        'expectedVersion': old == null
            ? (state?['version'])
            : (old['record'] as Map)['expectedVersion'],
        'data': data == null ? null : _payload(kind, data),
      },
    };
  }

  @override
  Future<void> apply(List<RecordChange> changes) async {
    if (changes.isEmpty) return;
    // Commit a reset, its history and upload intents together on the device.
    // Existing per-record receipts retain their normal retry behaviour.
    if (changes.any((c) => c.cascade || c.data == null)) {
      throw ArgumentError('Grouped maintenance changes must be record writes.');
    }
    final owners = changes.map((c) => c.ownerId).toSet();
    if (owners.length != 1) throw ArgumentError('Use one account per change.');
    final owner = owners.single;
    if (owner == LocalDatabase.guestOwnerId) {
      await applyRecordChanges(local, changes);
      return;
    }
    await _serial(() async {
      _owner(owner);
      final writes = <RecordChange>[];
      for (final change in changes) {
        writes.add(change);
        if (!_kinds.contains(change.kind)) continue;
        final vehicle = change.vehicleId ?? change.data!['vehicleId'] as String;
        final mutation = await _mutation(
          owner,
          change.kind,
          change.id,
          _copy(change.data!),
          vehicle,
        );
        writes.add(
          RecordChange.put(
            owner,
            'syncMutation',
            mutation['id'] as String,
            mutation,
            vehicleId: vehicle,
          ),
        );
      }
      _owner(owner);
      await applyRecordChanges(local, writes);
      pendingCount = (await local.list(owner, 'syncMutation')).length;
    });
    _schedule(owner);
  }

  @override
  Future<List<Map<String, Object?>>> list(
    int ownerId,
    String kind, {
    String? vehicleId,
  }) => local.list(ownerId, kind, vehicleId: vehicleId);

  @override
  Future<void> put(
    int ownerId,
    String kind,
    String id,
    Map<String, Object?> data, {
    String? vehicleId,
  }) async {
    if (ownerId == LocalDatabase.guestOwnerId || !_kinds.contains(kind)) {
      return local.put(ownerId, kind, id, data, vehicleId: vehicleId);
    }
    await _serial(() async {
      _owner(ownerId);
      final vehicle = kind == 'vehicle'
          ? id
          : vehicleId ?? data['vehicleId'] as String;
      final mutation = await _mutation(ownerId, kind, id, _copy(data), vehicle);
      var enqueue = true;
      if (kind == 'telemetry' || kind == 'dtc') {
        final previous = await _find(
          ownerId,
          'syncMutation',
          mutation['id'] as String,
        );
        final oldTime = previous == null
            ? null
            : DateTime.tryParse(
                ((previous['record'] as Map)['data'] as Map)['timestamp']
                        as String? ??
                    '',
              );
        final time = DateTime.tryParse(data['timestamp'] as String? ?? '');
        enqueue = oldTime == null || time != null && !time.isBefore(oldTime);
      }
      _owner(ownerId);
      await applyRecordChanges(local, [
        RecordChange.put(ownerId, kind, id, data, vehicleId: vehicle),
        if (enqueue)
          RecordChange.put(
            ownerId,
            'syncMutation',
            mutation['id'] as String,
            mutation,
            vehicleId: vehicle,
          ),
      ]);
      pendingCount = (await local.list(ownerId, 'syncMutation')).length;
    });
    _schedule(ownerId);
  }

  @override
  Future<void> remove(int ownerId, String kind, String id) async {
    if (kind == 'vehicle') return removeVehicle(ownerId, id);
    if (ownerId == LocalDatabase.guestOwnerId || !_kinds.contains(kind)) {
      return local.remove(ownerId, kind, id);
    }
    await _serial(() async {
      _owner(ownerId);
      final value = await _find(ownerId, kind, id);
      if (value == null) return;
      final vehicle = value['vehicleId'] as String;
      final mutation = await _mutation(
        ownerId,
        kind,
        id,
        null,
        vehicle,
        deleted: true,
      );
      await applyRecordChanges(local, [
        RecordChange.remove(ownerId, kind, id),
        RecordChange.put(
          ownerId,
          'syncMutation',
          mutation['id'] as String,
          mutation,
          vehicleId: vehicle,
        ),
      ]);
      pendingCount = (await local.list(ownerId, 'syncMutation')).length;
    });
    _schedule(ownerId);
  }

  @override
  Future<void> removeVehicle(int ownerId, String vehicleId) async {
    if (ownerId == LocalDatabase.guestOwnerId) {
      return local.removeVehicle(ownerId, vehicleId);
    }
    await _serial(() async {
      _owner(ownerId);
      final mutation = await _mutation(
        ownerId,
        'vehicle',
        vehicleId,
        null,
        vehicleId,
        deleted: true,
      );
      await applyRecordChanges(local, [
        RecordChange.removeVehicle(ownerId, vehicleId),
        // Keep the deletion intent outside the removed vehicle's cache rows.
        RecordChange.put(
          ownerId,
          'syncMutation',
          mutation['id'] as String,
          mutation,
        ),
      ]);
      pendingCount = (await local.list(ownerId, 'syncMutation')).length;
    });
    _schedule(ownerId);
  }

  /// Upgrade existing installations: unsynchronized records are queued once.
  /// Booking drafts, chat transcripts and device preferences are never queued.
  Future<void> _bootstrap(int owner) async {
    for (final kind in _kinds) {
      for (final value in await local.list(owner, kind)) {
        _owner(owner);
        final id = value['id'] as String;
        final vehicle = kind == 'vehicle' ? id : value['vehicleId'] as String;
        final key = _key(kind, id, value, vehicle);
        if (await _find(owner, 'syncMutation', key) != null) {
          continue;
        }
        // Only the newest observation per metric/vehicle is uploaded on upgrade.
        if (kind == 'telemetry' || kind == 'dtc') {
          final newer = (await local.list(owner, kind, vehicleId: vehicle)).any(
            (other) =>
                (kind == 'dtc' || other['metric'] == value['metric']) &&
                DateTime.parse(other['timestamp'] as String)
                    .isAfter(DateTime.parse(value['timestamp'] as String)),
          );
          if (newer) continue;
        }
        final previous = await _find(owner, 'syncVersion', key);
        if (previous?['data'] is Map &&
            _same(kind, value, _copy(previous!['data'] as Map))) {
          continue;
        }
        final mutation = await _mutation(owner, kind, id, value, vehicle);
        await local.put(
          owner,
          'syncMutation',
          key,
          mutation,
          vehicleId: vehicle,
        );
      }
    }
  }

  Future<Map<String, Object?>> _call(
    int owner,
    String action,
    Map<String, Object?> args,
  ) async {
    _owner(owner);
    final result = await session.invokeFunction(
      'client-data',
      action,
      args,
      ownerId: owner,
    );
    _owner(owner);
    return result;
  }

  Future<void> _import(int owner, Map<String, Object?> row) async {
    _owner(owner);
    final kind = row['kind'] as String;
    if (!_kinds.contains(kind)) {
      throw StateError('The server returned an unsupported record.');
    }
    final id = row['id'] as String, vehicle = row['vehicleId'] as String;
    final data = row['data'] is Map ? _copy(row['data'] as Map) : null;
    final key = _key(kind, id, data, vehicle);
    await local.put(owner, 'syncCloud', key, {
      'id': key,
      'record': row,
    }, vehicleId: vehicle);
    final pending = await _find(owner, 'syncMutation', key);
    if (pending != null) {
      // Safe upgrade adoption only when the untouched local and native values
      // already agree. An uncertain receipt must keep its original payload.
      final record = _copy(pending['record'] as Map);
      if (pending['attempted'] != true &&
          record['expectedVersion'] == null &&
          record['deleted'] != true &&
          data != null &&
          _same(kind, _copy(record['data'] as Map), data)) {
        record['expectedVersion'] = row['version'];
        await local.put(owner, 'syncMutation', key, {
          ...pending,
          'requestId': _uuid(),
          'record': record,
        }, vehicleId: vehicle);
      }
      return;
    }
    final changes = <RecordChange>[];
    if (row['deleted'] == true) {
      if (kind == 'vehicle' &&
          (await local.list(
            owner,
            'syncMutation',
          )).any((m) => (m['record'] as Map)['vehicleId'] == vehicle)) {
        return;
      }
      changes.add(
        kind == 'vehicle'
            ? RecordChange.removeVehicle(owner, id)
            : RecordChange.remove(owner, kind, id),
      );
    } else if (data != null) {
      if (kind == 'vehicle') {
        final current = await _find(owner, 'vehicle', id);
        // Scanner pairing/protocol are specific to this device.
        data.addAll({
          'ownerId': owner,
          for (final field in ['scannerAddress', 'scannerName', 'protocolId'])
            if (current?[field] != null) field: current![field],
        });
      }
      if (kind == 'telemetry' || kind == 'dtc') {
        final all = await local.list(owner, kind, vehicleId: vehicle);
        final time = DateTime.parse(data['timestamp'] as String);
        if (all.any(
          (r) =>
              (kind == 'dtc' || r['metric'] == data['metric']) &&
              DateTime.parse(r['timestamp'] as String).isAfter(time),
        )) {
          return;
        }
      }
      changes.add(RecordChange.put(owner, kind, id, data, vehicleId: vehicle));
    }
    changes.add(
      RecordChange.put(owner, 'syncVersion', key, {
        'version': row['version'],
        'remoteId': row['remoteId'],
        'data': data == null ? null : _payload(kind, data),
      }, vehicleId: vehicle),
    );
    _owner(owner);
    await applyRecordChanges(local, changes);
  }

  Future<void> _pull(int owner) async {
    final snapshot = await _call(owner, 'snapshot', {});
    await _serial(() async {
      _owner(owner);
      for (final raw in snapshot['records'] as List) {
        await _import(owner, _copy(raw as Map));
      }
      final protocols = snapshot['protocols'] as List;
      await applyRecordChanges(local, [
        for (final row in await local.list(owner, 'dtcProtocol'))
          RecordChange.remove(owner, 'dtcProtocol', row['id'] as String),
        for (final raw in protocols)
          RecordChange.put(
            owner,
            'dtcProtocol',
            (raw as Map)['id'] as String,
            _copy(raw),
          ),
      ]);
    });
  }

  Future<void> synchronize(int owner) {
    _owner(owner);
    if (canSync?.call() == false) return Future<void>.value();
    if (_sync != null) {
      if (_syncOwner == owner) return _sync!;
      return _sync!.catchError((Object _) {}).then((_) => synchronize(owner));
    }
    if (_syncOwner != owner) {
      error = null;
      pendingCount = 0;
      lastSyncedAt = null;
    }
    _syncOwner = owner;
    final run = _synchronize(owner);
    _sync = run;
    run.then<void>(
      (_) {
        if (identical(_sync, run)) _sync = null;
      },
      onError: (Object _, StackTrace _) {
        if (identical(_sync, run)) _sync = null;
      },
    );
    return run;
  }

  Future<void> _synchronize(int owner) async {
    busy = true;
    error = null;
    _notify();
    try {
      await _serial(() => _bootstrap(owner));
      await _pull(owner);
      final pending = await _serial(() => local.list(owner, 'syncMutation'));
      int priority(Map<String, Object?> m) =>
          switch ((m['record'] as Map)['kind']) {
            'vehicle' => 0,
            'interval' => 1,
            'serviceRecord' => 2,
            'dtcResolution' => 4,
            _ => 3,
          };
      pending.sort((a, b) => priority(a).compareTo(priority(b)));
      for (final queued in pending.take(100)) {
        _owner(owner);
        final current = await _serial(
          () => _find(owner, 'syncMutation', queued['id'] as String),
        );
        if (current == null) continue;
        // Send the exact frozen receipt payload until a definite response arrives.
        try {
          await _serial(() async {
            _owner(owner);
            final latest = await _find(
              owner,
              'syncMutation',
              current['id'] as String,
            );
            if (latest?['requestId'] == current['requestId']) {
              await local.put(owner, 'syncMutation', current['id'] as String, {
                ...current,
                'attempted': true,
              }, vehicleId: (current['record'] as Map)['vehicleId'] as String);
            }
          });
          final response = await _call(owner, 'write', {
            'requestId': current['requestId'],
            'record': current['record'],
          });
          final row = _copy(response['record'] as Map);
          final sent = current['record'] as Map;
          if (row['kind'] != sent['kind'] ||
              row['id'] != sent['id'] ||
              row['vehicleId'] != sent['vehicleId']) {
            throw StateError('The server returned a mismatched record.');
          }
          await _serial(() async {
            _owner(owner);
            final latest = await _find(
              owner,
              'syncMutation',
              current['id'] as String,
            );
            if (latest?['requestId'] == current['requestId']) {
              await applyRecordChanges(local, [
                RecordChange.remove(
                  owner,
                  'syncMutation',
                  current['id'] as String,
                ),
                RecordChange.put(
                  owner,
                  'syncVersion',
                  current['id'] as String,
                  {
                    'version': row['version'],
                    'remoteId': row['remoteId'],
                    'data': sent['data'],
                  },
                  vehicleId: sent['vehicleId'] as String,
                ),
              ]);
              if (row['data'] is Map || row['deleted'] == true) {
                await _import(owner, row);
              }
            } else if (latest != null) {
              final record = _copy(latest['record'] as Map)
                ..['expectedVersion'] = row['version'];
              await local.put(owner, 'syncMutation', latest['id'] as String, {
                ...latest,
                'requestId': _uuid(),
                'record': record,
              }, vehicleId: record['vehicleId'] as String);
              await local.put(owner, 'syncVersion', latest['id'] as String, {
                'version': row['version'],
                'remoteId': row['remoteId'],
                'data': sent['data'],
              }, vehicleId: sent['vehicleId'] as String);
            }
          });
        } on SupabaseAccountApiException catch (failure) {
          if (failure.status < 400 ||
              failure.status >= 500 ||
              failure.invalidSession ||
              failure.status == 429) {
            rethrow;
          }
          await _serial(() async {
            _owner(owner);
            final latest = await _find(
              owner,
              'syncMutation',
              current['id'] as String,
            );
            if (latest?['requestId'] == current['requestId']) {
              await local.put(
                owner,
                'syncMutation',
                latest!['id'] as String,
                {
                  ...latest,
                  'error': failure.message,
                  'errorCode': failure.code,
                },
                vehicleId: (latest['record'] as Map)['deleted'] == true
                    ? null
                    : (latest['record'] as Map)['vehicleId'] as String,
              );
            }
          });
        }
      }
      await _pull(owner);
      _owner(owner);
      final remaining = await local.list(owner, 'syncMutation');
      pendingCount = remaining.length;
      if (remaining.any((m) => m['error'] != null)) {
        error = 'Some records need your review in Cloud sync.';
      }
      lastSyncedAt = DateTime.now();
      await onSynchronized?.call();
    } catch (failure) {
      if (!_closed && session.currentOwnerId == owner) {
        pendingCount = (await local.list(owner, 'syncMutation')).length;
        error = failure is AccountServiceUnavailableException
            ? 'Offline. Changes are saved on this device.'
            : '$failure';
      }
      rethrow;
    } finally {
      busy = false;
      _notify();
      if (!_closed &&
          session.currentOwnerId == owner &&
          pendingCount > 0 &&
          error == null) {
        _schedule(owner);
      }
    }
  }

  Future<List<Map<String, Object?>>> pending(int owner) async {
    _owner(owner);
    return local.list(owner, 'syncMutation');
  }

  Future<List<Map<String, Object?>>> archivedVehicles(int owner) async {
    final result = await _call(owner, 'archived', {});
    return (result['records'] as List).map((raw) => _copy(raw as Map)).toList();
  }

  Future<void> restoreVehicle(int owner, Map<String, Object?> archived) async {
    if (busy) throw StateError('Wait for synchronization to finish.');
    if (canSync?.call() == false) {
      throw StateError(
        'Stop background monitoring before restoring a vehicle.',
      );
    }
    if (archived['kind'] != 'vehicle' ||
        archived['deleted'] != true ||
        archived['data'] is! Map ||
        archived['version'] is! String) {
      throw StateError(
        'Refresh archived vehicles before restoring this vehicle.',
      );
    }
    await _serial(() async {
      _owner(owner);
      final id = archived['id'] as String;
      if ((await local.list(
        owner,
        'syncMutation',
      )).any((m) => (m['record'] as Map)['vehicleId'] == id)) {
        throw StateError(
          'Review pending changes for this vehicle before restoring it.',
        );
      }
      final data = _copy(archived['data'] as Map)..['ownerId'] = owner;
      final mutation = await _mutation(owner, 'vehicle', id, data, id);
      (mutation['record'] as Map)['expectedVersion'] = archived['version'];
      await applyRecordChanges(local, [
        RecordChange.put(owner, 'vehicle', id, data, vehicleId: id),
        RecordChange.put(
          owner,
          'syncMutation',
          mutation['id'] as String,
          mutation,
          vehicleId: id,
        ),
      ]);
      pendingCount = (await local.list(owner, 'syncMutation')).length;
    });
    await synchronize(owner);
  }

  /// Review explicitly chooses the latest server version or retries the local
  /// edit against that version; no conflict is resolved by last-write-wins.
  Future<void> resolve(int owner, String key, {required bool useCloud}) async {
    if (busy) throw StateError('Wait for synchronization to finish.');
    if (canSync?.call() == false) {
      throw StateError(
        'Stop background monitoring before resolving cloud changes.',
      );
    }
    await _serial(() async {
      _owner(owner);
      final mutation = await _find(owner, 'syncMutation', key);
      if (mutation == null) return;
      final cached = await _find(owner, 'syncCloud', key);
      final cloud = cached == null ? null : _copy(cached['record'] as Map);
      if (cloud == null && !useCloud) {
        throw StateError('Refresh cloud records before retrying this change.');
      }
      if (useCloud) {
        await local.remove(owner, 'syncMutation', key);
        if (cloud != null) {
          await _import(owner, cloud);
        } else {
          final record = mutation['record'] as Map;
          if (record['kind'] == 'vehicle') {
            await local.removeVehicle(owner, record['id'] as String);
          } else {
            await local.remove(
              owner,
              record['kind'] as String,
              record['id'] as String,
            );
          }
        }
      } else {
        final record = _copy(mutation['record'] as Map)
          ..['expectedVersion'] = cloud!['version'];
        await local.put(owner, 'syncMutation', key, {
          'id': key,
          'requestId': _uuid(),
          'record': record,
        }, vehicleId: record['vehicleId'] as String);
      }
    });
    await synchronize(owner);
  }

  Future<void> get settled async {
    await _sync?.catchError((Object _) {});
    await _writes;
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    onSynchronized = null;
    super.dispose();
  }
}
