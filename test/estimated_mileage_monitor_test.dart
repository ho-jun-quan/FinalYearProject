import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:carcare_mobileapp/obd/obd_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mock_scanner.dart';
import 'support/memory_record_store.dart';

// Exercise the monitor's controller-listener boundary independently of transport
// timing. ECU commands and decoders are covered by vehicle_speed_telemetry_test.
void publish(DiagnosticsMonitor monitor, ObdReading? reading) {
  monitor.controller.ready = true;
  monitor.controller.bluetoothConnected = true;
  monitor.controller.speed = reading;
  // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
  monitor.controller.notifyListeners();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MemoryRecordStore store;
  late LocalVehicleRepository vehicles;
  late DiagnosticsMonitor monitor;
  late Vehicle vehicle;

  setUp(() async {
    store = MemoryRecordStore();
    vehicles = LocalVehicleRepository(store);
    vehicle = const Vehicle(
      id: 'car',
      ownerId: 1,
      plate: 'ABC1',
      make: 'Proton',
      model: 'Saga',
      year: 2020,
      mileage: 14999,
      mileageFractionKm: .95,
    );
    await vehicles.save(1, vehicle);
    monitor = DiagnosticsMonitor(
      telemetry: TelemetryRepository(store),
      onAlert: (title, body, {bool severe = false}) async {},
      transport: MockScanner({}),
      backgroundWorker: true,
      cancelAlarm: () async {},
    );
    await monitor.bind(
      ownerId: 1,
      vehicleId: vehicle.id,
      scannerAddress: null,
      scannerName: null,
    );
  });

  tearDown(() async {
    await monitor.unbind();
    monitor.dispose();
  });

  test('speed updates persisted odometer and every maintenance item without duplicate distance', () async {
    final time = DateTime.now().subtract(const Duration(seconds: 10));
    publish(monitor, ObdReading(60, 'km/h', time));
    publish(
      monitor,
      ObdReading(60, 'km/h', time.add(const Duration(seconds: 2))),
    );
    final last = ObdReading(120, 'km/h', time.add(const Duration(seconds: 4)));
    publish(monitor, last);
    publish(monitor, last);
    await monitor.disconnect();
    final saved = (await vehicles.list(1)).single;
    expect(saved.estimatedOdometerKm, closeTo(15000 + 1 / 30, 1e-8));
    expect(saved.mileageEstimated, isTrue);
    expect(monitor.odometerVehicle!.toJson(), saved.toJson());
    final oil = MaintenanceInterval.create(
      vehicleId: vehicle.id,
      name: 'Oil',
      kmInterval: 5000,
      daysInterval: 0,
      baselineMileage: 10000,
      baselineDate: time,
    );
    final atf = oil.copyWith(name: 'ATF', kmInterval: 10000);
    expect(oil.status(saved.mileage).due, isTrue);
    expect(atf.status(saved.mileage).remainingKm, 5000);
    final samples = await monitor.telemetry.samples(1, vehicle.id);
    expect(samples.where((sample) => sample.metric == 'speed'), hasLength(1));
  });

  test('read failures and disconnects do not invent distance', () async {
    final time = DateTime.now().subtract(const Duration(seconds: 10));
    publish(monitor, ObdReading(60, 'km/h', time));
    publish(
      monitor,
      ObdReading(
        null,
        'km/h',
        time.add(const Duration(seconds: 2)),
        error: 'NO DATA',
      ),
    );
    publish(
      monitor,
      ObdReading(60, 'km/h', time.add(const Duration(seconds: 4))),
    );
    await monitor.disconnect();
    publish(
      monitor,
      ObdReading(60, 'km/h', time.add(const Duration(seconds: 6))),
    );
    await monitor.disconnect();
    expect((await vehicles.list(1)).single.estimatedOdometerKm, 14999.95);
  });

  test(
    'manual correction drains estimates and establishes a fresh baseline',
    () async {
      final time = DateTime.now().subtract(const Duration(seconds: 10));
      publish(monitor, ObdReading(60, 'km/h', time));
      publish(
        monitor,
        ObdReading(60, 'km/h', time.add(const Duration(seconds: 2))),
      );
      final corrected = await monitor.correctOdometer(1, vehicle.id, 14000);
      expect(corrected.estimatedOdometerKm, 14000);
      expect(corrected.mileageEstimated, isFalse);
      publish(
        monitor,
        ObdReading(60, 'km/h', time.add(const Duration(seconds: 4))),
      );
      publish(
        monitor,
        ObdReading(60, 'km/h', time.add(const Duration(seconds: 6))),
      );
      await monitor.disconnect();
      expect(
        (await vehicles.list(1)).single.estimatedOdometerKm,
        closeTo(14000 + 1 / 30, 1e-8),
      );
    },
  );

  test(
    'switching vehicles does not carry the previous speed segment',
    () async {
      final other = vehicle.copyWith(plate: 'XYZ1');
      final json = other.toJson()..['id'] = 'other';
      await vehicles.save(1, Vehicle.fromJson(json));
      final time = DateTime.now().subtract(const Duration(seconds: 10));
      publish(monitor, ObdReading(100, 'km/h', time));
      await monitor.bind(
        ownerId: 1,
        vehicleId: 'other',
        scannerAddress: null,
        scannerName: null,
      );
      publish(
        monitor,
        ObdReading(100, 'km/h', time.add(const Duration(seconds: 2))),
      );
      await monitor.disconnect();
      expect(
        (await vehicles.list(1))
            .every((item) => item.estimatedOdometerKm == 14999.95),
        isTrue,
      );
    },
  );
}
