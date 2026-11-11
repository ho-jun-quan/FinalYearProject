import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:carcare_mobileapp/features/auth/remote_account_session.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/auth/supabase_account_api.dart';
import 'package:carcare_mobileapp/features/bookings/bookings.dart';
import 'package:carcare_mobileapp/features/bookings/supabase_booking_repository.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';

import 'support/memory_record_store.dart';

const wid = '00000000-0000-4000-8000-000000000001';
const sid = '00000000-0000-4000-8000-000000000002';
const rid = '00000000-0000-4000-8000-000000000003';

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
  late Booking draft;
  setUp(() async {
    store = MemoryRecordStore();
    session = Session();
    repo = SupabaseBookingRepository(store: store, session: session);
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
    draft = Booking.create(
      vehicleId: v.id,
      scheduledAt: DateTime.now().add(const Duration(days: 1)),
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
  test('directory and available slots parse real server identifiers', () async {
    session.handle = (action, args) async => action == 'workshops'
        ? {
            'workshops': [
              {
                'id': wid,
                'name': 'Garage',
                'address': 'Town',
                'distanceKm': 2.0,
              },
            ],
          }
        : {
            'slots': [
              {
                'id': sid,
                'workshopId': wid,
                'startsAt': DateTime.now()
                    .add(const Duration(days: 1))
                    .toIso8601String(),
                'endsAt': DateTime.now()
                    .add(const Duration(days: 1, hours: 1))
                    .toIso8601String(),
                'available': 2,
              },
            ],
          };
    expect((await repo.workshops(1)).single.id, wid);
    expect((await repo.availableSlots(1, wid)).single.available, 2);
  });
  test(
    'remote refresh merges statuses while preserving local drafts',
    () async {
      await repo.save(1, draft);
      final other = Booking.fromJson({
        ...draft.toJson(),
        'id': 'other',
        'remoteId': rid,
        'status': 'onHold',
        'revision': 3,
      });
      session.handle = (action, args) async => {
        'bookings': [other.toJson()],
      };
      final all = await repo.refreshBookings(1);
      expect(all, hasLength(2));
      expect(
        all.firstWhere((b) => b.id == 'other').status,
        BookingStatus.onHold,
      );
    },
  );
}
