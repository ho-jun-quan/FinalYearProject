import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:carcare_mobileapp/features/auth/remote_account_session.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/auth/supabase_account_api.dart';
import 'package:carcare_mobileapp/features/bookings/bookings.dart';
import 'package:carcare_mobileapp/features/bookings/workshop_schedule.dart';
import 'package:carcare_mobileapp/features/bookings/supabase_booking_repository.dart';
import 'package:carcare_mobileapp/features/bookings/supabase_workshop_directory.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';

import 'support/memory_record_store.dart';

const wid = '00000000-0000-4000-8000-000000000001';
const sid = '00000000-0000-4000-8000-000000000002';
const rid = '00000000-0000-4000-8000-000000000003';

class Directory implements WorkshopDirectory {
  List<Workshop> rows = [
    const Workshop(id: wid, name: 'Garage', address: 'Town'),
  ];
  Future<List<Workshop>> Function()? load;
  @override
  Future<List<Workshop>> list() async => load == null ? rows : await load!();
  @override
  void close() {}
}

class Session implements RemoteAccountSession {
  @override
  int? currentOwnerId = 1;
  final calls = <Map<String, Object?>>[];
  late Future<Map<String, Object?>> Function(String, Map<String, Object?>)
  handle;
  @override
  Future<Map<String, Object?>> invokeFunction(
    String functionName,
    String action,
    Map<String, Object?> values, {
    required int ownerId,
  }) async {
    expect(functionName, 'client-bookings');
    expect(ownerId, 1);
    // Availability is a separate preflight; mutation handlers below model only
    // the durable request and its acknowledgement/retry behaviour.
    if (action == 'availability') return {'complete': true, 'occupancy': []};
    calls.add({
      'action': action,
      ...jsonDecode(jsonEncode(values)) as Map<String, dynamic>,
    });
    return handle(action, values);
  }
}

void main() {
  late MemoryRecordStore store;
  late Session session;
  late SupabaseBookingRepository repo;
  late Directory directory;
  late Booking draft;
  setUp(() async {
    store = MemoryRecordStore();
    session = Session();
    directory = Directory();
    repo = SupabaseBookingRepository(
      store: store,
      session: session,
      directory: directory,
    );
    final v = Vehicle(
      id: 'local-car',
      ownerId: 1,
      plate: 'AAA123',
      make: 'Proton',
      model: 'Saga',
      year: 2020,
      mileage: 1000,
    );
    await LocalVehicleRepository(store).save(1, v);
    final schedule = await WorkshopSchedule.generate(
      directory.rows.single,
      day: DateTime.now().add(const Duration(days: 1)),
    );
    draft = Booking.create(
      vehicleId: v.id,
      scheduledAt: schedule.slots.first.startsAt,
      workshopName: 'Garage',
      customerSnapshot: {'name': 'Owner'},
      vehicleSnapshot: v.toJson(),
    ).copyWith(workshopId: wid, slotId: sid);
    session.handle = (action, args) async => {
      'booking': {
        ...(args['booking'] as Map? ?? draft.toJson()),
        'id': draft.id,
        'remoteId': rid,
        'status': action == 'cancel' ? 'cancelled' : 'pending',
        'revision': 1,
        'dispatchRecipientCount': 1,
      },
    };
  });
  test('server acknowledgement promotes a draft and concurrent double submit creates one request', () async {
    await repo.save(1, draft);
    final both = await Future.wait([
      repo.submit(1, draft),
      repo.submit(1, draft),
    ]);
    expect(session.calls.length, 1);
    expect(both.first.remoteId, rid);
    expect(both.last.id, draft.id);
    expect((await repo.list(1)).single.status, BookingStatus.pending);
    expect(await store.list(1, 'bookingMutation'), isEmpty);
  });
  test(
    'uncertain submission retains immutable retry payload and request UUID',
    () async {
      Map<String, Object?>? first;
      var attempts = 0;
      session.handle = (action, args) async {
        attempts++;
        if (attempts == 1) {
          first = jsonDecode(jsonEncode(args)) as Map<String, dynamic>;
          throw const AuthException('Connection timed out');
        }
        expect(args, first);
        return {
          'booking': {
            ...(args['booking'] as Map),
            'remoteId': rid,
            'status': 'pending',
            'revision': 1,
          },
        };
      };
      await repo.save(1, draft);
      await expectLater(repo.submit(1, draft), throwsA(isA<AuthException>()));
      final cached = (await repo.list(1)).single;
      expect(cached.submissionPending, isTrue);
      expect(cached.statusLabel, 'Awaiting server confirmation');
      await expectLater(
        repo.save(1, draft.copyWith(notes: 'Changed')),
        throwsStateError,
      );
      final ack = await repo.retryPending(1, cached);
      expect(ack.remoteId, rid);
      expect(attempts, 2);
      expect(await store.list(1, 'bookingMutation'), isEmpty);
    },
  );
  test(
    'checklist draft metadata stays local and labelled notes submit once',
    () async {
      final request = draft.copyWith(
        selectedMaintenanceItems: {'oil': 'Engine oil'},
        additionalNotes: 'Check noise',
        notes: 'Selected maintenance items:\n- Engine oil\n\nCheck noise',
      );
      await repo.save(1, request);
      final saved = (await repo.list(1)).single;
      expect(saved.selectedMaintenanceItems, {'oil': 'Engine oil'});
      expect(saved.additionalNotes, 'Check noise');
      await repo.submit(1, saved);
      final payload = session.calls.single['booking'] as Map;
      expect(payload['notes'], request.notes);
      expect(payload.containsKey('selectedMaintenanceItems'), isFalse);
      expect(payload.containsKey('additionalNotes'), isFalse);
    },
  );
  test('explicit slot rejection unlocks the draft for correction', () async {
    session.handle = (action, args) async =>
        throw const SupabaseAccountApiException(
          'Slot unavailable',
          code: 'slot_unavailable',
          status: 409,
        );
    await repo.save(1, draft);
    await expectLater(repo.submit(1, draft), throwsA(isA<AuthException>()));
    expect((await repo.list(1)).single.submissionPending, isFalse);
    await repo.save(1, draft.copyWith(notes: 'New slot needed'));
  });
  test(
    'a changed identity cannot receive the late response in its cache',
    () async {
      session.handle = (action, args) async {
        session.currentOwnerId = 2;
        return {
          'booking': {...draft.toJson(), 'remoteId': rid, 'status': 'pending'},
        };
      };
      await repo.save(1, draft);
      await expectLater(repo.submit(1, draft), throwsStateError);
      expect(await store.list(2, 'booking'), isEmpty);
      expect((await store.list(1, 'booking')).single['remoteId'], isNull);
    },
  );
  test(
    'remote cancellation is acknowledged before local terminal status',
    () async {
      await repo.save(1, draft);
      await repo.submit(1, draft);
      await repo.cancel(1, draft.id);
      expect(session.calls.last['action'], 'cancel');
      expect(session.calls.last['expectedRevision'], 1);
      expect((await repo.list(1)).single.status, BookingStatus.cancelled);
    },
  );
  test(
    'directory identifiers and generated slots retain verified availability',
    () async {
      expect((await repo.workshops(1)).single.id, wid);
      expect(
        session.calls,
        isEmpty,
        reason: 'Directory must not use the broken booking RPC',
      );
      final slots = await repo.availableSlots(1, wid);
      expect(slots, isNotEmpty);
      expect(
        slots.every((s) => s.workshopId == wid && s.available == 2),
        isTrue,
      );
    },
  );
  test(
    'favourites persist locally and remain isolated between accounts',
    () async {
      await repo.setWorkshopFavourite(1, wid, true);
      await repo.setWorkshopFavourite(1, wid, true);
      final reopened = SupabaseBookingRepository(
        store: store,
        session: session,
        directory: directory,
      );
      expect((await reopened.workshops(1)).single.isFavourite, isTrue);
      session.currentOwnerId = 2;
      expect((await reopened.workshops(2)).single.isFavourite, isFalse);
      session.currentOwnerId = 1;
      await repo.setWorkshopFavourite(1, wid, false);
      expect((await repo.workshops(1)).single.isFavourite, isFalse);
      expect(session.calls, isEmpty);
      expect(await store.list(1, 'syncMutation'), isEmpty);
    },
  );
  test('directory filters distance only when explicitly requested', () async {
    directory.rows = [
      const Workshop(
        id: wid,
        name: 'Nearby',
        address: 'Town',
        latitude: 3,
        longitude: 101,
      ),
      const Workshop(
        id: sid,
        name: 'Far away',
        address: 'Other town',
        latitude: 4,
        longitude: 102,
      ),
      const Workshop(id: rid, name: 'Unknown location', address: 'Town'),
    ];
    expect(await repo.workshops(1, latitude: 3, longitude: 101), hasLength(3));
    final nearby = await repo.workshops(
      1,
      latitude: 3,
      longitude: 101,
      radiusKm: 25,
    );
    expect(nearby.single.id, wid);
    expect(nearby.single.distanceKm, closeTo(0, 0.001));
    expect(session.calls, isEmpty);
  });
  test('late directory results cannot cross an account change', () async {
    directory.load = () async {
      session.currentOwnerId = 2;
      return directory.rows;
    };
    await expectLater(repo.workshops(1), throwsStateError);
  });
  test(
    'concurrent refreshes share a request and preserve local drafts',
    () async {
      await repo.save(1, draft);
      final other = Booking.fromJson({
        ...draft.toJson(),
        'id': 'other',
        'remoteId': rid,
        'vehicleId': 'portal-car',
        'status': 'onHold',
        'revision': 3,
      });
      final response = Completer<Map<String, Object?>>();
      session.handle = (action, args) => response.future;
      final unfiltered = repo.refreshBookings(1);
      final filtered = repo.refreshBookings(1, vehicleId: 'local-car');
      response.complete({
        'bookings': [other.toJson()],
      });
      for (final records in await Future.wait([unfiltered, filtered])) {
        expect(records, hasLength(2));
        final imported = records.singleWhere((b) => b.id == 'other');
        expect(imported.status, BookingStatus.onHold);
        expect(imported.vehicleId, 'local-car');
      }
      expect(session.calls.map((call) => call['action']), ['list']);
    },
  );
  test('a slow refresh cannot undo an acknowledged cancellation', () async {
    await repo.save(1, draft);
    final submitted = await repo.submit(1, draft);
    final response = Completer<Map<String, Object?>>();
    session.handle = (action, args) async {
      if (action == 'list') return response.future;
      return {
        'booking': {
          ...submitted.toJson(),
          'status': 'cancelled',
          'revision': submitted.revision + 1,
        },
      };
    };
    final refresh = repo.refreshBookings(1);
    await repo.cancel(1, draft.id);
    response.complete({
      'bookings': [submitted.toJson()],
    });
    expect((await refresh).single.status, BookingStatus.cancelled);
  });
  test(
    'emergency GPS sends a retained offline fix and no obsolete wait fields',
    () async {
      final recorded = DateTime.now().toUtc().subtract(
        const Duration(minutes: 20),
      );
      final emergency = Booking.fromJson({
        ...draft.toJson(),
        'emergency': true,
        'remoteId': rid,
        'revision': 2,
        'status': 'pending',
        'locationConsent': true,
        'latitude': 3.0,
        'longitude': 101.0,
        'locationRecordedAt': recorded.toIso8601String(),
      });
      session.handle = (action, args) async => {'booking': emergency.toJson()};
      await repo.updateEmergencyJourney(1, emergency);
      expect(session.calls.single['action'], 'update_eta');
      expect(session.calls.single['latitude'], 3.0);
      expect(
        session.calls.single['locationRecordedAt'],
        recorded.toIso8601String(),
      );
      expect(session.calls.single.containsKey('towingWaitMinutes'), isFalse);
    },
  );
  test(
    'emergency GPS termination carries no location and prevents further calls',
    () async {
      final emergency = Booking.fromJson({
        ...draft.toJson(),
        'emergency': true,
        'remoteId': rid,
        'revision': 2,
        'status': 'pending',
        'locationConsent': true,
        'latitude': 3.0,
        'longitude': 101.0,
        'locationRecordedAt': DateTime.now().toUtc().toIso8601String(),
      });
      session.handle = (action, args) async => {
        'booking': {...emergency.toJson(), 'trackingTerminated': true},
      };
      final stopped = await repo.updateEmergencyJourney(
        1,
        emergency,
        trackingTerminated: true,
      );
      expect(session.calls.single['trackingTerminated'], isTrue);
      expect(session.calls.single.containsKey('latitude'), isFalse);
      await repo.updateEmergencyJourney(1, stopped);
      expect(session.calls, hasLength(1));
    },
  );
  test(
    'emergency submission sends an explicit null ETA even if the draft has one',
    () async {
      final draftEta = DateTime.now().toUtc().add(const Duration(minutes: 30));
      final emergency = Booking.fromJson({
        ...draft.toJson(),
        'emergency': true,
        'eta': draftEta.toIso8601String(),
        'locationConsent': true,
        'latitude': null,
        'longitude': null,
        'towingWaitMinutes': 30,
        'towingWaitUntil': DateTime.now().toIso8601String(),
      });
      session.handle = (action, args) async => {
        'booking': {
          ...(args['booking'] as Map),
          'remoteId': rid,
          'appointmentId': rid,
          'status': 'pending',
          'revision': 1,
          'dispatchRecipientCount': 1,
        },
      };
      await repo.save(1, emergency);
      final ack = await repo.submit(1, emergency);
      expect(ack.status, BookingStatus.pending);
      expect(ack.eta, isNull);
      final body = session.calls.single['booking'] as Map;
      expect(body, containsPair('eta', null));
      expect(body.containsKey('towingWaitMinutes'), isFalse);
      expect(body.containsKey('towingWaitUntil'), isFalse);
      expect(body['locationConsent'], isTrue);
      expect(body['latitude'], isNull);

      session.handle = (action, args) async => {
        'booking': {...ack.toJson(), 'eta': args['eta'], 'revision': 2},
      };
      final updated = await repo.updateEmergencyJourney(1, ack, eta: draftEta);
      expect(session.calls.last['action'], 'update_eta');
      expect(session.calls.last['eta'], draftEta.toIso8601String());
      expect(updated.eta?.toUtc(), draftEta);
    },
  );
}
