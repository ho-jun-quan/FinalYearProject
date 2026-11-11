import 'package:carcare_mobileapp/features/maintenance/maintenance.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_record_store.dart';

void main() {
  late MemoryRecordStore store;
  late LocalMaintenanceRepository maintenance;
  late Vehicle vehicle;

  MaintenanceInterval interval({String remarks = ''}) =>
      MaintenanceInterval.create(
        vehicleId: vehicle.id,
        name: 'Engine oil',
        kmInterval: 5000,
        daysInterval: 180,
        baselineMileage: 10000,
        baselineDate: DateTime(2025, 1, 1),
        remarks: remarks,
      );

  setUp(() async {
    store = MemoryRecordStore();
    maintenance = LocalMaintenanceRepository(store);
    vehicle = Vehicle.create(
      ownerId: 1,
      plate: 'WXY1234',
      make: 'Proton',
      model: 'Saga',
      year: 2020,
      mileage: 12000,
    );
    await LocalVehicleRepository(store).save(1, vehicle);
  });

  test('existing intervals and history load with empty remarks', () {
    final legacyInterval = interval().toJson()..remove('remarks');
    expect(MaintenanceInterval.fromJson(legacyInterval).remarks, isEmpty);
    final legacyRecord = ServiceRecord(
      id: 'service',
      vehicleId: vehicle.id,
      intervalId: 'oil',
      name: 'Engine oil',
      mileage: 10000,
      performedAt: DateTime(2025, 1, 1),
      notes: 'Changed oil filter',
    ).toJson()..remove('remarks');
    final record = ServiceRecord.fromJson(legacyRecord);
    expect(record.remarks, isEmpty);
    expect(record.notes, 'Changed oil filter');
  });

  test('remarks persist through create, edit, and clear', () async {
    final item = interval(remarks: 'Use 5W-30\nReplace filter too');
    await maintenance.save(1, item);
    var saved = (await maintenance.list(1, vehicle.id)).single;
    expect(saved.remarks, 'Use 5W-30\nReplace filter too');
    expect(saved.copyWith(name: 'Oil and filter').remarks, item.remarks);

    await maintenance.save(1, saved.copyWith(remarks: 'Use 0W-20'));
    saved = (await maintenance.list(1, vehicle.id)).single;
    expect(saved.remarks, 'Use 0W-20');

    await maintenance.save(1, saved.copyWith(remarks: ''));
    saved = (await maintenance.list(1, vehicle.id)).single;
    expect(saved.remarks, isEmpty);
  });

  test(
    'reset snapshots remarks independently from completed-service notes',
    () async {
      final item = interval(remarks: 'Use the specified oil grade');
      await maintenance.save(1, item);
      final reset = await maintenance.reset(
        1,
        item,
        mileage: 12000,
        at: DateTime(2025, 2, 1),
        notes: 'Manually recorded completed service',
      );
      expect(reset.remarks, item.remarks);

      await maintenance.save(1, reset.copyWith(remarks: 'Next service remark'));
      final record = (await maintenance.history(1, vehicle.id)).single;
      expect(record.remarks, 'Use the specified oil grade');
      expect(record.notes, 'Manually recorded completed service');
      expect(ServiceRecord.fromJson(record.toJson()).remarks, record.remarks);
    },
  );
}
