import 'dart:convert';
import 'dart:math';

import '../../core/storage/record_store.dart';
import '../auth/remote_account_session.dart';
import '../auth/supabase_account_api.dart';
import '../vehicles/vehicles.dart';
import 'bookings.dart';

class SupabaseBookingRepository
    implements BookingRepository, PortalBookingRepository {
  SupabaseBookingRepository({required this.store, required this.session});
  final RecordStore store;
  final RemoteAccountSession session;
  final Random _random = Random.secure();
  Future<void> _tail = Future<void>.value();
  LocalBookingRepository get _local => LocalBookingRepository(store);
  void _owner(int owner) {
    if (session.currentOwnerId != owner) {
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

  Future<Map<String, Object?>> _call(
    int owner,
    String action,
    Map<String, Object?> args,
  ) async {
    _owner(owner);
    final result = await session.invokeFunction(
      'client-bookings',
      action,
      args,
      ownerId: owner,
    );
    _owner(owner);
    return result;
  }

  @override
  Future<List<Booking>> list(int ownerId, {String? vehicleId}) {
    _owner(ownerId);
    return _local.list(ownerId, vehicleId: vehicleId);
  }

  Future<bool> hasPending(int owner, String id) async =>
      (await store.list(owner, 'bookingMutation')).any((r) => r['id'] == id);
  @override
  Future<void> save(int ownerId, Booking booking) async {
    _owner(ownerId);
    if (await hasPending(ownerId, booking.id)) {
      throw StateError(
        'Retry the pending request before editing its saved details.',
      );
    }
    await _local.save(ownerId, booking);
  }

  @override
  Future<void> deleteDraft(int ownerId, String id) async {
    _owner(ownerId);
    if (await hasPending(ownerId, id)) {
      throw StateError(
        'A request is awaiting confirmation. Refresh or retry it first.',
      );
    }
    await _local.deleteDraft(ownerId, id);
  }

  @override
  Future<List<Workshop>> workshops(
    int ownerId, {
    double? latitude,
    double? longitude,
    double radiusKm = 25,
  }) async {
    final r = await _call(ownerId, 'workshops', {
      'latitude': latitude,
      'longitude': longitude,
      'radiusKm': radiusKm,
    });
    return (r['workshops'] as List).map((raw) {
      final v = Map<String, dynamic>.from(raw as Map);
      return Workshop(
        id: v['id'] as String,
        name: v['name'] as String,
        address: v['address'] as String,
        latitude: (v['latitude'] as num?)?.toDouble(),
        longitude: (v['longitude'] as num?)?.toDouble(),
        distanceKm: (v['distanceKm'] as num?)?.toDouble(),
      );
    }).toList();
  }

  @override
  Future<List<WorkshopSlot>> availableSlots(
    int ownerId,
    String workshopId, {
    DateTime? from,
  }) async {
    final r = await _call(ownerId, 'slots', {'workshopId': workshopId});
    return (r['slots'] as List)
        .map((raw) {
          final v = Map<String, dynamic>.from(raw as Map);
          return WorkshopSlot(
            id: v['id'] as String,
            workshopId: v['workshopId'] as String,
            startsAt: DateTime.parse(v['startsAt'] as String),
            endsAt: DateTime.parse(v['endsAt'] as String),
            available: (v['available'] as num).toInt(),
          );
        })
        .where((s) => s.available > 0)
        .toList();
  }

  Future<Booking> _mutate(int owner, String action, Booking booking) {
    final result = _tail.then((_) => _performMutation(owner, action, booking));
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<Booking> _performMutation(
    int owner,
    String action,
    Booking booking,
  ) async {
    _owner(owner);
    final cached = (await list(owner))
        .where((b) => b.id == booking.id)
        .firstOrNull;
    if (action == 'submit' &&
        cached?.remoteId != null &&
        !cached!.submissionPending) {
      return cached;
    }
    final existing = (await store.list(
      owner,
      'bookingMutation',
    )).where((r) => r['id'] == booking.id).firstOrNull;
    Map<String, Object?> args;
    if (existing != null) {
      if (existing['action'] != action) {
        throw StateError(
          'Retry the pending ${existing['action']} request first.',
        );
      }
      args = Map<String, Object?>.from(existing['args'] as Map);
    } else {
      if (action != 'cancel' &&
          !(await LocalVehicleRepository(store).list(owner))
              .any((v) => v.id == booking.vehicleId)) {
        throw StateError('Select a vehicle in this account.');
      }
      args = {
        'requestId': _uuid(),
        if (action != 'submit') 'remoteId': booking.remoteId,
        if (action != 'submit') 'expectedRevision': booking.revision,
        if (action != 'cancel')
          'booking': jsonDecode(jsonEncode(booking.toJson())),
      };
      await store.put(owner, 'bookingMutation', booking.id, {
        'id': booking.id,
        'action': action,
        'args': args,
      }, vehicleId: booking.vehicleId);
    }
    final pending = Booking.fromJson({
      ...booking.toJson(),
      'submissionPending': true,
    });
    await store.put(
      owner,
      'booking',
      booking.id,
      pending.toJson(),
      vehicleId: booking.vehicleId,
    );
    Map<String, Object?> r;
    try {
      r = await _call(owner, action, args);
    } on SupabaseAccountApiException catch (error) {
      if (error.status >= 400 && error.status < 500) {
        _owner(owner);
        await store.remove(owner, 'bookingMutation', booking.id);
        await store.put(owner, 'booking', booking.id, {
          ...booking.toJson(),
          'submissionPending': false,
        }, vehicleId: booking.vehicleId);
      }
      rethrow;
    }
    final row = Map<String, Object?>.from(r['booking'] as Map);
    if (row['id'] != booking.id || row['remoteId'] is! String) {
      throw StateError('The server returned a mismatched appointment.');
    }
    final confirmed = Booking.fromJson({
      ...row,
      'submissionPending': false,
      'lastSyncedAt': DateTime.now().toUtc().toIso8601String(),
    });
    await store.put(
      owner,
      'booking',
      booking.id,
      confirmed.toJson(),
      vehicleId: booking.vehicleId,
    );
    await store.remove(owner, 'bookingMutation', booking.id);
    _owner(owner);
    return confirmed;
  }

  @override
  Future<Booking> submit(int ownerId, Booking draft) =>
      _mutate(ownerId, 'submit', draft);
  @override
  Future<Booking> updateBooking(int ownerId, Booking booking) =>
      _mutate(ownerId, 'update', booking);
  @override
  Future<Booking> retryPending(int ownerId, Booking booking) async {
    _owner(ownerId);
    final pending = (await store.list(
      ownerId,
      'bookingMutation',
    )).where((r) => r['id'] == booking.id).firstOrNull;
    if (pending == null) {
      throw StateError('No pending request was found. Refresh appointments.');
    }
    return _mutate(ownerId, pending['action'] as String, booking);
  }

  @override
  Future<void> cancel(int ownerId, String id) async {
    final b = (await list(ownerId)).firstWhere((b) => b.id == id);
    if (b.remoteId == null && !b.submissionPending) {
      await _local.cancel(ownerId, id);
      return;
    }
    await _mutate(ownerId, 'cancel', b);
  }

  @override
  Future<List<Booking>> refreshBookings(
    int ownerId, {
    String? vehicleId,
  }) async {
    final r = await _call(ownerId, 'list', {});
    for (final raw in r['bookings'] as List) {
      _owner(ownerId);
      var b = Booking.fromJson(Map<String, Object?>.from(raw as Map));
      final vehicles = await LocalVehicleRepository(store).list(ownerId);
      final matching = vehicles
          .where(
            (v) =>
                v.id == b.vehicleId ||
                v.plate.trim().toUpperCase() ==
                    (b.vehicleSnapshot['plate'] as String? ?? '')
                        .trim()
                        .toUpperCase(),
          )
          .firstOrNull;
      if (matching != null) {
        b = Booking.fromJson({...b.toJson(), 'vehicleId': matching.id});
      }
      // A pending mutation keeps its exact retry payload until its receipt is
      // acknowledged; ordinary refresh must not change that payload.
      if (await hasPending(ownerId, b.id)) continue;
      await store.put(ownerId, 'booking', b.id, {
        ...b.toJson(),
        'lastSyncedAt': DateTime.now().toUtc().toIso8601String(),
      }, vehicleId: b.vehicleId);
    }
    return list(ownerId, vehicleId: vehicleId);
  }
}
