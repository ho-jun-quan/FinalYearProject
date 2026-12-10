import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:carcare_mobileapp/features/bookings/bookings.dart';
import 'package:carcare_mobileapp/features/bookings/emergency_journey.dart';
import 'package:carcare_mobileapp/features/settings/preferences.dart';

import 'support/memory_record_store.dart';

class JourneyRepository
    implements BookingRepository, EmergencyJourneyRepository {
  late Booking booking;
  bool offline = false;
  int attempts = 0;
  final sent = <Booking>[];
  int terminations = 0;
  Completer<void>? blocked;
  @override
  Future<List<Booking>> list(int ownerId, {String? vehicleId}) async => [
    booking,
  ];
  @override
  Future<Booking> updateEmergencyJourney(
    int ownerId,
    Booking value, {
    DateTime? eta,
    int? towingWaitMinutes,
    bool? locationConsent,
    bool trackingTerminated = false,
  }) async {
    attempts++;
    await blocked?.future;
    if (offline) throw StateError('offline');
    if (trackingTerminated) {
      terminations++;
      booking = Booking.fromJson({
        ...booking.toJson(),
        'trackingTerminated': true,
      });
    } else {
      sent.add(value);
      booking = value;
    }
    return booking;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Position position(DateTime at, double metres) => Position(
  latitude: metres / 111195,
  longitude: 0,
  timestamp: at,
  accuracy: 1,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

Booking request(DateTime now, {bool assigned = true, bool initial = true}) =>
    Booking(
      id: 'request',
      vehicleId: 'car',
      scheduledAt: now,
      createdAt: now,
      updatedAt: now,
      workshopName: 'Workshop',
      customerSnapshot: const {},
      vehicleSnapshot: const {},
      emergency: true,
      locationConsent: true,
      remoteId: 'remote',
      workshopId: assigned ? 'workshop' : null,
      status: BookingStatus.pending,
      latitude: initial ? 0 : null,
      longitude: initial ? 0 : null,
      locationRecordedAt: initial ? now : null,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;
  late double metres;
  late MemoryRecordStore store;
  late JourneyRepository repository;
  late EmergencyJourneyController controller;
  late int fixes;
  late bool permissionDenied;
  late StreamController<Position> stream;

  Future<void> settle() async {
    await pumpEventQueue();
    await controller.refresh();
    await pumpEventQueue();
  }

  void create() {
    controller = EmergencyJourneyController(
      repository,
      store,
      now: () => now,
      locate: () async {
        fixes++;
        if (permissionDenied) throw const JourneyException('denied');
        return position(now, metres);
      },
      positions: () => stream.stream,
    );
    controller.activate(1);
  }

  setUp(() {
    now = DateTime.utc(2026, 12, 3);
    metres = 0;
    fixes = 0;
    permissionDenied = false;
    store = MemoryRecordStore();
    repository = JourneyRepository()..booking = request(now);
    stream = StreamController<Position>.broadcast();
    create();
  });
  tearDown(() async {
    controller.dispose();
    await stream.close();
  });

  test('interval boundaries are inclusive at 50m and 100m', () {
    for (final (distance, minutes) in [
      (0.0, 5),
      (50.0, 5),
      (50.001, 3),
      (99.999, 3),
      (100.0, 1),
    ]) {
      expect(
        EmergencyJourneyController.transmissionInterval(distance),
        Duration(minutes: minutes),
      );
    }
  });

  test('interval uses displacement from the last acknowledged fix', () async {
    await settle();
    now = now.add(const Duration(minutes: 1));
    metres = 60;
    await settle();
    expect(repository.sent, isEmpty);
    now = now.add(const Duration(minutes: 1));
    metres = 110;
    await settle();
    expect(repository.sent, hasLength(1));
    now = now.add(const Duration(minutes: 1));
    metres = 120;
    await settle();
    expect(repository.sent, hasLength(1));
    now = now.add(const Duration(minutes: 4));
    await settle();
    expect(repository.sent, hasLength(2));
  });

  test(
    'offline failure retains the latest fix without advancing the origin',
    () async {
      await settle();
      repository.offline = true;
      now = now.add(const Duration(minutes: 1));
      metres = 120;
      await settle();
      expect(repository.sent, isEmpty);
      now = now.add(const Duration(minutes: 1));
      metres = 150;
      await settle();
      final queued = (await store.list(1, 'emergencyGpsSession')).single;
      expect((queued['latest'] as Map)['lat'], closeTo(150 / 111195, 0.000001));
      expect((queued['sent'] as Map)['lat'], 0);
      repository.offline = false;
      await settle();
      expect(repository.sent, hasLength(1));
      expect(repository.sent.single.latitude, closeTo(150 / 111195, 0.000001));
    },
  );

  test(
    'unassigned initial fix is shared once with updates disabled after restart',
    () async {
      await settle();
      controller.dispose();
      store = MemoryRecordStore();
      repository.booking = request(now, assigned: false);
      create();
      controller.setAutomaticUpdates(false);
      await settle();
      expect(repository.sent, isEmpty);
      controller.dispose();
      create();
      controller.setAutomaticUpdates(false);
      repository.booking = repository.booking.copyWith(workshopId: 'assigned');
      await settle();
      expect(repository.sent, hasLength(1));
      now = now.add(const Duration(minutes: 20));
      metres = 500;
      await settle();
      expect(repository.sent, hasLength(1));
    },
  );

  test(
    'arrival stops permanently and synchronizes termination after an outage',
    () async {
      await settle();
      repository.booking = Booking.fromJson({
        ...repository.booking.toJson(),
        'workshopLatitude': 0.001,
        'workshopLongitude': 0,
      });
      repository.offline = true;
      now = now.add(const Duration(minutes: 1));
      metres = 111.195;
      await settle();
      expect(controller.isTerminated(repository.booking), isTrue);
      final captured = fixes;
      controller.setAutomaticUpdates(false);
      controller.setAutomaticUpdates(true);
      now = now.add(const Duration(minutes: 10));
      metres = 500;
      repository.offline = false;
      await settle();
      expect(fixes, captured);
      expect(repository.terminations, 1);
      expect(repository.sent, isEmpty);
      controller.dispose();
      create();
      await settle();
      expect(fixes, captured);
      expect(repository.terminations, 1);
    },
  );

  test(
    'permission denial leaves request active and initial fix can follow later',
    () async {
      await settle();
      controller.dispose();
      store = MemoryRecordStore();
      repository.booking = request(now, initial: false);
      permissionDenied = true;
      create();
      controller.setAutomaticUpdates(false);
      await settle();
      expect(controller.isTerminated(repository.booking), isFalse);
      expect(repository.sent, isEmpty);
      permissionDenied = false;
      await settle();
      expect(repository.sent, hasLength(1));
      final captured = fixes;
      await settle();
      expect(fixes, captured);
    },
  );

  test(
    'minimised sessions continue and completion stops GPS acquisition',
    () async {
      await settle();
      controller.setForeground(false);
      now = now.add(const Duration(minutes: 1));
      metres = 150;
      stream.add(position(now, metres));
      await settle();
      expect(repository.sent, hasLength(1));
      repository.booking = repository.booking.copyWith(
        status: BookingStatus.completed,
      );
      final captured = fixes;
      now = now.add(const Duration(minutes: 1));
      await settle();
      expect(fixes, captured);
    },
  );

  test('overlapping refreshes produce one transmission', () async {
    await settle();
    now = now.add(const Duration(minutes: 1));
    metres = 150;
    repository.blocked = Completer<void>();
    final first = controller.refresh();
    await pumpEventQueue();
    final second = controller.refresh();
    repository.blocked!.complete();
    await Future.wait([first, second]);
    await pumpEventQueue();
    expect(repository.sent, hasLength(1));
  });

  test(
    'GPS preference defaults on and persists independently of consent',
    () async {
      final preferences = LocalPreferencesRepository(store);
      expect((await preferences.load(1)).automaticGpsUpdates, isTrue);
      await preferences.save(
        1,
        const AppPreferences(automaticGpsUpdates: false),
      );
      expect((await preferences.load(1)).automaticGpsUpdates, isFalse);
      expect(
        AppPreferences.fromJson({'theme': 'dark'}).automaticGpsUpdates,
        isTrue,
      );
    },
  );
  test('setting changes stop and resume active sessions immediately', () async {
    await settle();
    controller.setAutomaticUpdates(false);
    await settle();
    final captured = fixes;
    now = now.add(const Duration(minutes: 1));
    metres = 200;
    await settle();
    expect(repository.sent, isEmpty);
    expect(fixes, captured);
    controller.setAutomaticUpdates(true);
    await settle();
    expect(repository.sent, hasLength(1));
    expect(fixes, greaterThan(captured));
  });

  test('a native on-hold status alone does not terminate a journey', () async {
    await settle();
    repository.booking = repository.booking.copyWith(
      status: BookingStatus.onHold,
    );
    now = now.add(const Duration(minutes: 1));
    metres = 200;
    await settle();
    expect(repository.sent, hasLength(1));
    expect(controller.isTerminated(repository.booking), isFalse);
  });

  test(
    'stream fixes are persisted even while a network write is blocked',
    () async {
      await settle();
      now = now.add(const Duration(minutes: 1));
      metres = 120;
      repository.blocked = Completer<void>();
      final refreshing = controller.refresh();
      await pumpEventQueue();
      now = now.add(const Duration(seconds: 10));
      stream.add(position(now, 180));
      await pumpEventQueue();
      final queued = (await store.list(1, 'emergencyGpsSession')).single;
      expect((queued['latest'] as Map)['lat'], closeTo(180 / 111195, 0.000001));
      repository.blocked!.complete();
      await refreshing;
      await pumpEventQueue();
    },
  );
  test('initial scheduling uses successful transmission time after a delayed submission', () async {
    await settle();
    controller.dispose();
    store = MemoryRecordStore();
    final delayed = now.add(const Duration(minutes: 8));
    repository.booking = Booking.fromJson({
      ...request(now).toJson(),
      'locationTransmittedAt': delayed.toIso8601String(),
    });
    now = delayed;
    create();
    await settle();
    expect(repository.sent, isEmpty);
    now = now.add(const Duration(minutes: 4));
    await settle();
    expect(repository.sent, isEmpty);
    now = now.add(const Duration(minutes: 1));
    await settle();
    expect(repository.sent, hasLength(1));
  });

  test('connectivity recovery flushes the latest queued fix even if movement contracts', () async {
    await settle();
    repository.offline = true;
    now = now.add(const Duration(minutes: 1));
    metres = 120;
    await settle();
    now = now.add(const Duration(minutes: 1));
    metres = 10;
    repository.offline = false;
    await settle();
    expect(repository.sent, hasLength(1));
    expect(repository.sent.single.latitude, closeTo(10 / 111195, 0.000001));
  });
  test(
    'a late submission cannot start tracking under another account',
    () async {
      await settle();
      final late = Booking.fromJson({
        ...request(now).toJson(),
        'id': 'late-submission',
      });
      await controller.start(late, ownerId: 2);
      expect(controller.bookings.containsKey(late.id), isFalse);
      final sessions = await store.list(1, 'emergencyGpsSession');
      expect(sessions.any((row) => row['id'] == late.id), isFalse);
      expect(await store.list(2, 'emergencyGpsSession'), isEmpty);
    },
  );
}
