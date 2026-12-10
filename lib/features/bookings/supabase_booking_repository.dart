import 'dart:convert';
import 'dart:math';

import '../../core/storage/record_store.dart';
import '../auth/auth_repository.dart';
import '../auth/remote_account_session.dart';
import '../auth/supabase_account_api.dart';
import '../vehicles/vehicles.dart';
import 'bookings.dart';
import 'supabase_workshop_directory.dart';
import 'workshop_schedule.dart';

class SupabaseBookingRepository
    implements
        BookingRepository,
        PortalBookingRepository,
        EmergencyJourneyRepository,
        ServiceSlotRepository {
  SupabaseBookingRepository({
    required this.store,
    required this.session,
    required this.directory,
  });
  final RecordStore store;
  final RemoteAccountSession session;
  final WorkshopDirectory directory;
  final Random _random = Random.secure();
  // Shared by booking repositories in the app's UI isolate. Keep the fresh
  // availability check and request together so another local form cannot race
  // them. Other devices/processes still need a server-side guard for atomicity.
  static Future<void> _tail = Future<void>.value();
  final _refreshes = <int, Future<List<Booking>>>{};
  LocalBookingRepository get _local => LocalBookingRepository(store);

  @override
  Future<Booking> updateEmergencyJourney(
    int ownerId,
    Booking booking, {
    DateTime? eta,
    int? towingWaitMinutes,
    bool? locationConsent,
    bool trackingTerminated = false,
  }) async {
    _owner(ownerId);
    if (booking.trackingTerminated) return booking;
    if (!booking.activeEmergency || await hasPending(ownerId, booking.id)) {
      throw StateError(
        'Refresh this emergency request before updating its arrival.',
      );
    }
    final result = await _call(ownerId, 'update_eta', {
      'requestId': _uuid(),
      'remoteId': booking.remoteId,
      'expectedRevision': booking.revision,
      if (eta != null) 'eta': eta.toUtc().toIso8601String(),
      if (trackingTerminated) 'trackingTerminated': true,
      'locationConsent': ?locationConsent,
      if (!trackingTerminated &&
          locationConsent != false &&
          booking.locationConsent &&
          booking.latitude != null &&
          booking.longitude != null &&
          booking.locationRecordedAt != null &&
          !booking.locationRecordedAt!.isAfter(
            DateTime.now().add(const Duration(minutes: 1)),
          )) ...{
        'latitude': booking.latitude,
        'longitude': booking.longitude,
        'locationRecordedAt': booking.locationRecordedAt!
            .toUtc()
            .toIso8601String(),
      },
    });
    final updated = Booking.fromJson(
      Map<String, Object?>.from(result['booking'] as Map),
    );
    // Remote imports use native vehicle IDs; preserve the local vehicle mapping.
    final mapped = Booking.fromJson({
      ...updated.toJson(),
      'vehicleId': booking.vehicleId,
    });
    await _serialize(() async {
      _owner(ownerId);
      await store.put(
        ownerId,
        'booking',
        mapped.id,
        mapped.toJson(),
        vehicleId: mapped.vehicleId,
      );
    });
    return mapped;
  }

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
    double? radiusKm,
  }) async {
    _owner(ownerId);
    if ((latitude == null) != (longitude == null) ||
        latitude != null && (!latitude.isFinite || latitude.abs() > 90) ||
        longitude != null && (!longitude.isFinite || longitude.abs() > 180) ||
        radiusKm != null &&
            (!radiusKm.isFinite || radiusKm <= 0 || radiusKm > 100)) {
      throw ArgumentError('Invalid workshop search coordinates or radius.');
    }
    final workshops = await directory.list();
    _owner(ownerId);
    final favourites = (await store.list(
      ownerId,
      'workshopFavourite',
    )).map((record) => record['id']).toSet();
    _owner(ownerId);
    return workshops
        .map((workshop) {
          double? distance;
          if (latitude != null &&
              longitude != null &&
              workshop.latitude != null &&
              workshop.longitude != null) {
            final lat1 = latitude * pi / 180;
            final lat2 = workshop.latitude! * pi / 180;
            final dLat = lat2 - lat1;
            final dLon = (workshop.longitude! - longitude) * pi / 180;
            final a =
                pow(sin(dLat / 2), 2) +
                cos(lat1) * cos(lat2) * pow(sin(dLon / 2), 2);
            distance = 12742 * asin(sqrt(a.clamp(0, 1)));
          }
          return Workshop(
            id: workshop.id,
            name: workshop.name,
            address: workshop.address,
            latitude: workshop.latitude,
            longitude: workshop.longitude,
            distanceKm: distance,
            isFavourite: favourites.contains(workshop.id),
            openingTime: workshop.openingTime,
            closingTime: workshop.closingTime,
            slotCapacity: workshop.slotCapacity,
            timeZone: workshop.timeZone,
          );
        })
        .where(
          (workshop) =>
              radiusKm == null ||
              latitude == null ||
              workshop.distanceKm != null && workshop.distanceKm! <= radiusKm,
        )
        .toList()
      ..sort((a, b) {
        final distance = (a.distanceKm ?? double.infinity).compareTo(
          b.distanceKm ?? double.infinity,
        );
        if (distance != 0) return distance;
        final name = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return name != 0 ? name : a.id.compareTo(b.id);
      });
  }

  @override
  Future<void> setWorkshopFavourite(
    int ownerId,
    String workshopId,
    bool favourite,
  ) async {
    _owner(ownerId);
    // The existing backend has no favourites API. Keep these on this device,
    // isolated by local account owner, outside the Supabase upload queue.
    if (favourite) {
      await store.put(ownerId, 'workshopFavourite', workshopId, {
        'id': workshopId,
      });
    } else {
      await store.remove(ownerId, 'workshopFavourite', workshopId);
    }
    _owner(ownerId);
  }

  @override
  Future<List<WorkshopSlot>> availableSlots(
    int ownerId,
    String workshopId, {
    DateTime? from,
  }) async {
    return (await serviceSlots(ownerId, workshopId, day: from)).slots;
  }

  @override
  Future<WorkshopSlotDay> serviceSlots(
    int ownerId,
    String workshopId, {
    DateTime? day,
    DateTime? initialStart,
    String? bookingId,
  }) async {
    _owner(ownerId);
    final workshop = (await directory.list())
        .where((w) => w.id == workshopId)
        .firstOrNull;
    _owner(ownerId);
    if (workshop == null) {
      throw const AuthException('This workshop is not accepting requests.');
    }
    final schedule = await WorkshopSchedule.generate(
      workshop,
      day: day,
      initialStart: initialStart,
    );
    if (schedule.slots.isEmpty) return schedule;
    final result = await _call(ownerId, 'availability', {
      'workshopId': workshopId,
      'startsAt': schedule.slots.first.startsAt.toUtc().toIso8601String(),
      'endsAt': schedule.slots.last.endsAt.toUtc().toIso8601String(),
      'excludeBookingId': bookingId,
    });
    if (result['complete'] != true || result['occupancy'] is! List) {
      throw const AuthException(
        'Could not verify workshop availability. Please retry.',
      );
    }
    final occupancy = <int, int>{};
    for (final raw in result['occupancy'] as List) {
      final row = Map<String, dynamic>.from(raw as Map);
      final count = (row['count'] as num).toInt();
      if (count < 0) {
        throw const AuthException(
          'The workshop returned invalid availability.',
        );
      }
      occupancy[DateTime.parse(row['startsAt'] as String)
              .millisecondsSinceEpoch] =
          count;
    }
    return WorkshopSlotDay(
      day: schedule.day,
      timeZone: schedule.timeZone,
      slots: [
        for (final slot in schedule.slots)
          WorkshopSlot(
            id: slot.id,
            workshopId: slot.workshopId,
            startsAt: slot.startsAt,
            endsAt: slot.endsAt,
            available: max(
              0,
              workshop.slotCapacity -
                  (occupancy[slot.startsAt.millisecondsSinceEpoch] ?? 0),
            ),
            capacity: workshop.slotCapacity,
            isPast: slot.isPast,
            timeZone: slot.timeZone,
            localStartsAt: slot.localStartsAt,
            localEndsAt: slot.localEndsAt,
            utcOffsetMinutes: slot.utcOffsetMinutes,
            scheduleDay: slot.scheduleDay,
          ),
      ],
    );
  }

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<Booking> _mutate(int owner, String action, Booking booking) =>
      _serialize(() => _performMutation(owner, action, booking));

  Future<void> _checkRoutineCapacity(
    int owner,
    String action,
    Booking booking,
  ) async {
    if (booking.emergency || (action != 'submit' && action != 'update')) return;
    final workshopId = booking.workshopId;
    if (workshopId == null || booking.slotId == null) {
      throw const BookingNotSubmittedException(
        'Choose an available appointment slot.',
      );
    }
    late WorkshopSlotDay schedule;
    try {
      // Read all customers' aggregate availability, not the local booking cache.
      // During rescheduling, exclude this booking's existing reservation only.
      schedule = await serviceSlots(
        owner,
        workshopId,
        initialStart: booking.scheduledAt,
        bookingId: action == 'update' ? booking.remoteId : null,
      );
    } catch (error) {
      throw BookingNotSubmittedException(
        error is AuthException
            ? '${error.message} Your booking request was not sent.'
            : 'Could not verify availability. Your booking request was not sent. Please retry.',
      );
    }
    _owner(owner);
    final slot = schedule.slots
        .where(
          (slot) =>
              slot.workshopId == workshopId &&
              slot.startsAt.isAtSameMomentAs(booking.scheduledAt),
        )
        .firstOrNull;
    if (slot == null || !slot.selectable) {
      throw const SupabaseAccountApiException(
        'That appointment slot is no longer available. Choose another slot.',
        code: 'slot_unavailable',
        status: 409,
      );
    }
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
      await _checkRoutineCapacity(owner, action, booking);
      _owner(owner);
      // These fields only restore the local form. The compatible portal API
      // receives the labelled list in notes, not a second task checklist.
      final payload = booking.toJson()
        ..remove('selectedMaintenanceItems')
        ..remove('additionalNotes');
      if (booking.emergency) {
        if (action == 'submit') payload['eta'] = null;
        payload.remove('towingWaitMinutes');
        payload.remove('towingWaitUntil');
        payload.remove('locationTransmittedAt');
        payload.remove('trackingTerminated');
      }
      args = {
        'requestId': _uuid(),
        if (action != 'submit') 'remoteId': booking.remoteId,
        if (action != 'submit') 'expectedRevision': booking.revision,
        if (action != 'cancel') 'booking': jsonDecode(jsonEncode(payload)),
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
    if (confirmed.emergency &&
        action == 'submit' &&
        (confirmed.dispatchRecipientCount < 1 ||
            confirmed.workshopMode == WorkshopMode.selected &&
                confirmed.appointmentId == null)) {
      // Keep the exact mutation for a safe receipt retry after an invalid ACK.
      throw StateError(
        'The server did not confirm emergency delivery. Retry this pending request.',
      );
    }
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
    _owner(ownerId);
    // The appointments screen and emergency polling can refresh together.
    final all = await _refreshes.putIfAbsent(ownerId, () async {
      try {
        return await _refresh(ownerId);
      } finally {
        _refreshes.remove(ownerId);
      }
    });
    _owner(ownerId);
    return vehicleId == null ? all : list(ownerId, vehicleId: vehicleId);
  }

  Future<List<Booking>> _refresh(int ownerId) async {
    final r = await _call(ownerId, 'list', {});
    final bookings = r['bookings'] as List;
    if (bookings.isEmpty) return list(ownerId);

    // Read the pending IDs and write the cache without racing a mutation ACK.
    // Keep the network fetch out of the mutation queue.
    return _serialize(() async {
      _owner(ownerId);
      final vehicles = await LocalVehicleRepository(store).list(ownerId);
      final pendingIds = {
        for (final row in await store.list(ownerId, 'bookingMutation'))
          row['id'],
      };
      final cachedRows = {
        for (final row in await store.list(ownerId, 'booking')) row['id']: row,
      };
      final changes = <RecordChange>[];
      final syncedAt = DateTime.now().toUtc().toIso8601String();
      for (final raw in bookings) {
        final booking = Booking.fromJson(Map<String, Object?>.from(raw as Map));
        final cached = cachedRows[booking.id];
        // Keep an unresolved retry intact and ignore responses older than a
        // mutation that completed while the list was in flight.
        if (pendingIds.contains(booking.id) ||
            (cached?['remoteId'] == booking.remoteId &&
                ((cached?['revision'] as num?)?.toInt() ?? 0) >
                    booking.revision)) {
          continue;
        }
        final plate = (booking.vehicleSnapshot['plate'] as String? ?? '')
            .trim()
            .toUpperCase();
        final match = vehicles
            .where(
              (v) =>
                  v.id == booking.vehicleId ||
                  v.plate.trim().toUpperCase() == plate,
            )
            .firstOrNull;
        final vehicleId = match?.id ?? booking.vehicleId;
        changes.add(
          RecordChange.put(ownerId, 'booking', booking.id, {
            ...booking.toJson(),
            'vehicleId': vehicleId,
            'lastSyncedAt': syncedAt,
          }, vehicleId: vehicleId),
        );
      }
      _owner(ownerId);
      if (changes.isNotEmpty) await applyRecordChanges(store, changes);
      return list(ownerId);
    });
  }
}
