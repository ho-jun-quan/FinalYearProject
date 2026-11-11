import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_record_store.dart';

void main() {
  late MemoryRecordStore store;
  late LocalVehicleRepository repository;
  late Vehicle vehicle;

  setUp(() async {
    store = MemoryRecordStore();
    repository = LocalVehicleRepository(store);
    vehicle = Vehicle.create(
      ownerId: 1,
      plate: 'ABC 123',
      make: 'Proton',
      model: 'Saga',
      year: 2020,
      mileage: 12000,
    );
    await repository.save(1, vehicle);
  });

  test('old records default to an exact manual odometer', () {
    final legacy = vehicle.toJson()
      ..remove('mileageFractionKm')
      ..remove('mileageEstimated')
      ..remove('odometerRevision');
    final loaded = Vehicle.fromJson(legacy);
    expect(loaded.mileage, 12000);
    expect(loaded.estimatedOdometerKm, 12000);
    expect(loaded.mileageFractionKm, 0);
    expect(loaded.mileageEstimated, isFalse);
    expect(loaded.odometerRevision, 0);
  });

  test(
    'short distances survive repository reloads and accumulate whole km',
    () async {
      await repository.addEstimatedDistance(
        1,
        vehicle.id,
        0.75,
        expectedOdometerRevision: 0,
      );
      final reopened = LocalVehicleRepository(store);
      final updated = await reopened.addEstimatedDistance(
        1,
        vehicle.id,
        0.5,
        expectedOdometerRevision: 0,
      );
      expect(updated!.mileage, 12001);
      expect(updated.mileageFractionKm, 0.25);
      expect(updated.estimatedOdometerKm, 12001.25);
      expect(updated.mileageEstimated, isTrue);
      expect(updated.odometerRevision, 0);
      final saved = (await reopened.list(1)).single;
      expect(saved.toJson(), updated.toJson());
      expect(Vehicle.fromJson(saved.toJson()).toJson(), saved.toJson());
    },
  );

  test(
    'concurrent repository instances cannot lose distance increments',
    () async {
      final other = LocalVehicleRepository(store);
      await Future.wait([
        repository.addEstimatedDistance(
          1,
          vehicle.id,
          0.75,
          expectedOdometerRevision: 0,
        ),
        other.addEstimatedDistance(
          1,
          vehicle.id,
          0.5,
          expectedOdometerRevision: 0,
        ),
      ]);
      expect((await repository.list(1)).single.estimatedOdometerKm, 12001.25);
    },
  );

  test(
    'manual correction accepts lower or higher readings and resets fraction',
    () async {
      await repository.addEstimatedDistance(
        1,
        vehicle.id,
        4.5,
        expectedOdometerRevision: 0,
      );
      final lower = await repository.overrideMileage(1, vehicle.id, 11900);
      expect(lower.mileage, 11900);
      expect(lower.mileageFractionKm, 0);
      expect(lower.mileageEstimated, isFalse);
      expect(lower.odometerRevision, 1);
      final higher = await repository.overrideMileage(1, vehicle.id, 12500);
      expect(higher.mileage, 12500);
      expect(higher.odometerRevision, 2);
      final resumed = await repository.addEstimatedDistance(
        1,
        vehicle.id,
        0.25,
        expectedOdometerRevision: higher.odometerRevision,
      );
      expect(resumed!.estimatedOdometerKm, 12500.25);
      expect(resumed.mileageEstimated, isTrue);
    },
  );

  test(
    'manual correction invalidates queued distance from the old baseline',
    () async {
      final other = LocalVehicleRepository(store);
      final correction = repository.overrideMileage(1, vehicle.id, 11000);
      final obsoleteDistance = other.addEstimatedDistance(
        1,
        vehicle.id,
        4,
        expectedOdometerRevision: 0,
      );
      await correction;
      expect(await obsoleteDistance, isNull);
      expect((await repository.list(1)).single.estimatedOdometerKm, 11000);
    },
  );

  test(
    'stale metadata saves preserve estimates and corrected odometers',
    () async {
      final stale = (await repository.list(1)).single;
      await repository.addEstimatedDistance(
        1,
        vehicle.id,
        2.5,
        expectedOdometerRevision: 0,
      );
      await repository.save(1, stale.copyWith(scannerName: 'ELM327'));
      var saved = (await repository.list(1)).single;
      expect(saved.estimatedOdometerKm, 12002.5);
      expect(saved.mileageEstimated, isTrue);
      expect(saved.scannerName, 'ELM327');
      await repository.overrideMileage(1, vehicle.id, 11000);
      await repository.save(1, stale.copyWith(model: 'Saga FLX'));
      saved = (await repository.list(1)).single;
      expect(saved.estimatedOdometerKm, 11000);
      expect(saved.mileageEstimated, isFalse);
      expect(saved.odometerRevision, 1);
      expect(saved.model, 'Saga FLX');
    },
  );

  test(
    'ordinary mileage edits remain monotonic and cannot undo correction',
    () async {
      final stale = (await repository.list(1)).single;
      await expectLater(
        repository.save(1, stale.copyWith(mileage: 11999)),
        throwsArgumentError,
      );
      await repository.save(1, stale.copyWith(mileage: 12500));
      final saved = (await repository.list(1)).single;
      expect(saved.mileage, 12500);
      expect(saved.mileageEstimated, isFalse);
      expect(saved.odometerRevision, 1);
      await expectLater(
        repository.save(1, stale.copyWith(mileage: 13000)),
        throwsStateError,
      );
    },
  );

  test(
    'distance and correction enforce ownership, existence and numeric validity',
    () async {
      for (final distance in [-1.0, double.nan, double.infinity, 1e100]) {
        await expectLater(
          repository.addEstimatedDistance(
            1,
            vehicle.id,
            distance,
            expectedOdometerRevision: 0,
          ),
          throwsArgumentError,
        );
      }
      await expectLater(
        repository.overrideMileage(1, vehicle.id, -1),
        throwsArgumentError,
      );
      await expectLater(
        repository.addEstimatedDistance(
          1,
          vehicle.id,
          1,
          expectedOdometerRevision: -1,
        ),
        throwsArgumentError,
      );
      await expectLater(
        repository.overrideMileage(2, vehicle.id, 100),
        throwsStateError,
      );
      await expectLater(
        repository.addEstimatedDistance(
          2,
          vehicle.id,
          1,
          expectedOdometerRevision: 0,
        ),
        throwsStateError,
      );
      await repository.delete(1, vehicle.id);
      await expectLater(
        repository.addEstimatedDistance(
          1,
          vehicle.id,
          1,
          expectedOdometerRevision: 0,
        ),
        throwsStateError,
      );
      await expectLater(
        repository.overrideMileage(1, vehicle.id, 100),
        throwsStateError,
      );
    },
  );
}
