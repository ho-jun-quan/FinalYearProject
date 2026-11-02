import 'package:flutter_test/flutter_test.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance.dart';
import 'package:carcare_mobileapp/features/bookings/bookings.dart';
import 'package:carcare_mobileapp/features/settings/preferences.dart';
import 'package:carcare_mobileapp/features/settings/notifications.dart';

import 'support/memory_record_store.dart';

void main() {
  late MemoryRecordStore store;
  late LocalVehicleRepository vehicles;
  late Vehicle vehicle;

  setUp(() async {
    store = MemoryRecordStore();
    vehicles = LocalVehicleRepository(store);
    vehicle = Vehicle.create(
      ownerId: 1,
      plate: ' wxx 1234 ',
      make: 'Proton',
      model: 'Saga',
      year: 2020,
      mileage: 12000,
    );
    await vehicles.save(1, vehicle);
  });

  group('vehicles', () {
    test(
      'normalizes plates, preserves scanner and round-trips all fields',
      () async {
        final updated = vehicle.copyWith(
          scannerAddress: '00:11:22:33:44:55',
          scannerName: 'ELM327',
          protocolId: 'proton-f133a2bb2f1a44de97371e08c70f9ad9',
          mileage: 12500,
        );
        await vehicles.save(1, updated);
        final saved = (await vehicles.list(1)).single;
        expect(saved.plate, 'WXX 1234');
        expect(saved.mileage, 12500);
        expect(saved.scannerAddress, '00:11:22:33:44:55');
        expect(saved.protocolId, updated.protocolId);
        expect(Vehicle.fromJson(saved.toJson()).toJson(), saved.toJson());
      },
    );
    test('account scope is enforced for read, write and delete', () async {
      expect(await vehicles.list(2), isEmpty);
      await expectLater(vehicles.save(2, vehicle), throwsArgumentError);
      await expectLater(vehicles.delete(2, vehicle.id), throwsStateError);
      expect((await vehicles.list(1)).single.id, vehicle.id);
    });
    test('rejects duplicate normalized plates within account only', () async {
      final duplicate = Vehicle.create(
        ownerId: 1,
        plate: 'WXX1234',
        make: 'Perodua',
        model: 'Myvi',
        year: 2021,
        mileage: 0,
      );
      await expectLater(vehicles.save(1, duplicate), throwsArgumentError);
      await vehicles.save(
        2,
        Vehicle.create(
          ownerId: 2,
          plate: 'WXX1234',
          make: 'Perodua',
          model: 'Myvi',
          year: 2021,
          mileage: 0,
        ),
      );
      expect(await vehicles.list(2), hasLength(1));
    });
    test(
      'invalid year, empty fields and decreasing mileage rejected',
      () async {
        await expectLater(
          vehicles.save(1, vehicle.copyWith(year: 1700)),
          throwsArgumentError,
        );
        await expectLater(
          vehicles.save(1, vehicle.copyWith(plate: ' ')),
          throwsArgumentError,
        );
        await expectLater(
          vehicles.save(1, vehicle.copyWith(mileage: -1)),
          throwsArgumentError,
        );
        await expectLater(
          vehicles.save(1, vehicle.copyWith(mileage: 11999)),
          throwsArgumentError,
        );
      },
    );
    test(
      'multiple vehicles retained and deletion removes associated records only',
      () async {
        final other = Vehicle.create(
          ownerId: 1,
          plate: 'BBB 22',
          make: 'Honda',
          model: 'City',
          year: 2022,
          mileage: 2000,
        );
        await vehicles.save(1, other);
        await store.put(1, 'dtc', 'dtc1', {
          'id': 'dtc1',
        }, vehicleId: vehicle.id);
        await store.put(1, 'booking', 'b2', {'id': 'b2'}, vehicleId: other.id);
        await vehicles.delete(1, vehicle.id);
        expect((await vehicles.list(1)).single.id, other.id);
        expect(await store.list(1, 'dtc'), isEmpty);
        expect(await store.list(1, 'booking'), hasLength(1));
      },
    );
  });

  group('maintenance logic', () {
    MaintenanceInterval interval({int km = 10000, int days = 180}) =>
        MaintenanceInterval.create(
          vehicleId: vehicle.id,
          name: 'Engine oil',
          kmInterval: km,
          daysInterval: days,
          baselineMileage: 2000,
          baselineDate: DateTime.utc(2025, 1, 1),
        );
    test(
      'due at exact mileage boundary and progress clamps after threshold',
      () {
        final item = interval();
        expect(item.status(11999, now: DateTime.utc(2025, 1, 2)).due, isFalse);
        final exact = item.status(12000, now: DateTime.utc(2025, 1, 2));
        expect(exact.due, isTrue);
        expect(exact.progress, 1.0);
        expect(exact.remainingKm, 0);
        expect(item.status(25000, now: DateTime.utc(2025, 1, 2)).progress, 1.0);
      },
    );
    test('time is an independent threshold, not combined with mileage', () {
      final item = interval();
      final before = item.status(
        2000,
        now: DateTime.utc(2025, 1, 1).add(const Duration(days: 179)),
      );
      expect(before.due, isFalse);
      expect(before.dueSoon, isTrue);
      expect(before.remainingDays, 1);
      expect(
        item
            .status(
              2000,
              now: DateTime.utc(2025, 1, 1).add(const Duration(days: 180)),
            )
            .due,
        isTrue,
      );
    });
    test('zero disables a threshold and negative elapsed values cannot count backward', () {
      final item = interval(km: 0);
      final status = item.status(999999, now: DateTime.utc(2024, 1, 1));
      expect(status.progress, 0);
      expect(status.due, isFalse);
      expect(
        interval(days: 0).status(11000, now: DateTime.utc(2030)).dueSoon,
        isTrue,
      );
    });
    test(
      'manual reset updates baseline and persists real service history',
      () async {
        final repo = LocalMaintenanceRepository(store);
        final item = interval();
        await repo.save(1, item);
        final performed = DateTime.now().subtract(const Duration(minutes: 1));
        final updated = await repo.reset(
          1,
          item,
          mileage: 12000,
          at: performed,
          notes: 'Replaced oil and filter',
        );
        expect(updated.baselineMileage, 12000);
        expect(updated.status(12000, now: performed).progress, 0);
        final record = (await repo.history(1, vehicle.id)).single;
        expect(record.mileage, 12000);
        expect(record.notes, 'Replaced oil and filter');
        expect((await repo.list(1, vehicle.id)).single.baselineDate, performed);
        await expectLater(
          repo.reset(1, updated, mileage: 11999),
          throwsArgumentError,
        );
      },
    );
    test('interval ownership and validation enforced', () async {
      final repo = LocalMaintenanceRepository(store);
      await expectLater(repo.save(2, interval()), throwsStateError);
      await expectLater(
        repo.save(1, interval(km: 0, days: 0)),
        throwsArgumentError,
      );
      await expectLater(
        repo.save(1, interval().copyWith(baselineMileage: 13000)),
        throwsArgumentError,
      );
      await expectLater(
        repo.save(
          1,
          interval().copyWith(
            baselineDate: DateTime.now().add(const Duration(days: 1)),
          ),
        ),
        throwsArgumentError,
      );
    });
  });

  group('booking drafts', () {
    Booking draft({bool emergency = false, bool consent = false}) =>
        Booking.create(
          vehicleId: vehicle.id,
          scheduledAt: DateTime.now().add(const Duration(days: 2)),
          workshopName: 'My selected workshop',
          customerSnapshot: {'name': 'Alex', 'phone': '0123456789'},
          vehicleSnapshot: vehicle.toJson(),
          dtcCodes: ['P0300', 'P0420'],
          telemetrySnapshot: {'rpm': 1450.0, 'coolantC': 91},
          emergency: emergency,
          workshopMode: WorkshopMode.nearby,
          transport: TransportMethod.flatbed,
          eta: DateTime.now().add(const Duration(minutes: 45)),
          locationConsent: consent,
          latitude: 3.139,
          longitude: 101.687,
          triggeredByFault: emergency,
        );
    test(
      'creates, edits and cancels drafts without fake portal statuses',
      () async {
        final repo = LocalBookingRepository(store);
        final item = draft();
        await repo.save(1, item);
        var saved = (await repo.list(1)).single;
        expect(saved.status, BookingStatus.draft);
        expect(saved.statusLabel, contains('not sent'));
        expect(saved.localOnly, isTrue);
        await repo.save(
          1,
          saved.copyWith(
            workshopName: 'Updated workshop',
            notes: 'Brake inspection',
          ),
        );
        saved = (await repo.list(1)).single;
        expect(saved.workshopName, 'Updated workshop');
        expect(saved.notes, 'Brake inspection');
        await repo.cancel(1, item.id);
        saved = (await repo.list(1)).single;
        expect(saved.status, BookingStatus.cancelled);
        expect(saved.isHistory, isTrue);
        await expectLater(repo.save(1, item), throwsStateError);
      },
    );
    test(
      'booking snapshots and emergency choices survive JSON persistence',
      () async {
        final item = draft(emergency: true, consent: true);
        await LocalBookingRepository(store).save(1, item);
        final saved = (await LocalBookingRepository(store).list(1)).single;
        expect(saved.vehicleSnapshot['plate'], vehicle.plate);
        expect(saved.customerSnapshot['name'], 'Alex');
        expect(saved.dtcCodes, ['P0300', 'P0420']);
        expect(saved.telemetrySnapshot['rpm'], 1450.0);
        expect(saved.workshopMode, WorkshopMode.nearby);
        expect(saved.transport, TransportMethod.flatbed);
        expect(saved.triggeredByFault, isTrue);
        expect(saved.latitude, 3.139);
        expect(saved.eta, item.eta);
        expect(Booking.fromJson(saved.toJson()).toJson(), saved.toJson());
      },
    );
    test('GPS is never stored without consent', () async {
      final item = draft(emergency: true);
      await LocalBookingRepository(store).save(1, item);
      expect(item.latitude, isNull);
      expect(item.toJson()['longitude'], isNull);
      expect(
        item.copyWith(locationConsent: false).toJson()['latitude'],
        isNull,
      );
    });
    test(
      'owner isolation, date validation and portal state integrity',
      () async {
        final repo = LocalBookingRepository(store);
        final item = draft();
        await expectLater(repo.save(2, item), throwsStateError);
        await expectLater(
          repo.save(1, item.copyWith(scheduledAt: DateTime(2020))),
          throwsArgumentError,
        );
        await expectLater(
          repo.save(1, item.copyWith(status: BookingStatus.approved)),
          throwsStateError,
        );
        await repo.save(1, item);
        expect(await repo.list(2), isEmpty);
        await expectLater(repo.cancel(2, item.id), throwsStateError);
        await repo.deleteDraft(1, item.id);
        expect(await repo.list(1), isEmpty);
      },
    );
    test(
      'emergency ETA and consented GPS are validated by the repository',
      () async {
        final repo = LocalBookingRepository(store);
        final missingEta = Booking.create(
          vehicleId: vehicle.id,
          scheduledAt: DateTime.now(),
          workshopName: 'Roadside workshop',
          customerSnapshot: {'name': 'Alex'},
          vehicleSnapshot: vehicle.toJson(),
          emergency: true,
        );
        await expectLater(repo.save(1, missingEta), throwsArgumentError);
        await expectLater(
          repo.save(1, draft(emergency: true).copyWith(eta: DateTime(2020))),
          throwsArgumentError,
        );
        await expectLater(
          repo.save(1, draft().copyWith(locationConsent: true)),
          throwsArgumentError,
        );
      },
    );
    test('missing backend returns actionable unavailable state', () async {
      const portal = UnavailableWorkshopPortalAdapter();
      expect(portal.isConfigured, isFalse);
      await expectLater(
        portal.submit(draft()),
        throwsA(isA<WorkshopPortalUnavailable>()),
      );
      await expectLater(
        portal.workshops(),
        throwsA(isA<WorkshopPortalUnavailable>()),
      );
    });
  });

  group('preferences and notifications', () {
    test('preferences persist independently per account', () async {
      final repo = LocalPreferencesRepository(store);
      expect((await repo.load(1)).theme, 'system');
      await repo.save(
        1,
        const AppPreferences(
          theme: 'dark',
          accentValue: 0xff00695c,
          notifications: false,
          language: 'ms',
        ),
      );
      expect((await repo.load(1)).language, 'ms');
      expect((await repo.load(1)).notifications, isFalse);
      expect((await repo.load(2)).theme, 'system');
      await expectLater(
        repo.save(1, const AppPreferences(theme: 'invalid')),
        throwsArgumentError,
      );
    });
    test(
      'fault reminders dedupe, remain owner scoped, and can be marked read',
      () async {
        final repo = LocalNotificationRepository(store);
        final item = AppNotification.create(
          title: 'Engine misfire',
          body: 'P0300',
          vehicleId: vehicle.id,
          dedupeKey: 'fault:P0300',
          severe: true,
          type: 'fault',
        );
        expect(await repo.add(1, item), isTrue);
        expect(
          await repo.add(
            1,
            AppNotification.create(
              title: 'Engine misfire',
              body: 'P0300',
              vehicleId: vehicle.id,
              dedupeKey: 'fault:P0300',
            ),
          ),
          isFalse,
        );
        expect(await repo.list(2), isEmpty);
        await repo.markRead(1, item.id);
        expect((await repo.list(1)).single.read, isTrue);
        await expectLater(repo.markRead(2, item.id), throwsStateError);
      },
    );
    test('maintenance resets allow the next cycle reminder', () async {
      final repo = LocalNotificationRepository(store);
      final old = MaintenanceInterval.create(
        vehicleId: vehicle.id,
        name: 'Oil',
        kmInterval: 10000,
        daysInterval: 180,
        baselineMileage: 2000,
        baselineDate: DateTime.utc(2025),
      );
      final now = DateTime.utc(2025, 2);
      expect(
        await repo.checkMaintenance(1, vehicle, [old], now: now),
        hasLength(1),
      );
      expect(await repo.checkMaintenance(1, vehicle, [old], now: now), isEmpty);
      final reset = old.copyWith(baselineMileage: 12000, baselineDate: now);
      expect(
        await repo.checkMaintenance(1, vehicle, [reset], now: now),
        isEmpty,
      );
      final later = vehicle.copyWith(mileage: 22000);
      expect(
        await repo.checkMaintenance(1, later, [reset], now: now),
        hasLength(1),
      );
    });
  });
}
