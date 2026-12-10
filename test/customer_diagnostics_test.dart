import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:carcare_mobileapp/app/app_controller.dart';
import 'package:carcare_mobileapp/core/connectivity/internet_monitor.dart';
import 'package:carcare_mobileapp/core/notifications/notification_gateway.dart';
import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/core/storage/record_store.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/diagnostics/background_diagnostics.dart';
import 'package:carcare_mobileapp/features/diagnostics/dtc_catalog.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/health/health_model.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:carcare_mobileapp/models/vehicle_protocol_catalog.dart';
import 'package:carcare_mobileapp/obd/obd_failure.dart';
import 'package:carcare_mobileapp/obd/obd_parser.dart';
import 'package:carcare_mobileapp/obd/obd_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'mock_scanner.dart';

class _MemoryStore implements RecordStore {
  final _rows = <String, Map<String, Object?>>{};
  @override
  Future<List<Map<String, Object?>>> list(
    int ownerId,
    String kind, {
    String? vehicleId,
  }) async => _rows.entries
      .where(
        (entry) =>
            entry.key.startsWith('$ownerId:$kind:') &&
            (vehicleId == null || entry.value['vehicleId'] == vehicleId),
      )
      .map((entry) => Map<String, Object?>.from(entry.value))
      .toList();
  @override
  Future<void> put(
    int ownerId,
    String kind,
    String id,
    Map<String, Object?> data, {
    String? vehicleId,
  }) async {
    _rows['$ownerId:$kind:$id'] = {...data, 'id': id, 'vehicleId': vehicleId};
  }

  @override
  Future<void> remove(int ownerId, String kind, String id) async {
    _rows.remove('$ownerId:$kind:$id');
  }

  @override
  Future<void> removeVehicle(int ownerId, String vehicleId) async {
    _rows.removeWhere(
      (key, value) =>
          key.startsWith('$ownerId:') && value['vehicleId'] == vehicleId,
    );
  }
}

class _GatedFaultStore extends _MemoryStore {
  final started = Completer<void>();
  final release = Completer<void>();
  @override
  Future<void> put(
    int ownerId,
    String kind,
    String id,
    Map<String, Object?> data, {
    String? vehicleId,
  }) async {
    if (kind == 'dtc') {
      if (!started.isCompleted) started.complete();
      await release.future;
    }
    await super.put(ownerId, kind, id, data, vehicleId: vehicleId);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(DtcCatalog.load);

  test('saved scanner connects with Universal after its profile is removed', () async {
    const service = MethodChannel('flutter_foreground_task/methods');
    const preferences = MethodChannel('plugins.flutter.io/shared_preferences');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(service, (_) async => false);
    messenger.setMockMethodCallHandler(
      preferences,
      (call) async => call.method == 'getAll' ? <String, Object>{} : true,
    );
    final store = _MemoryStore();
    final scanner = MockScanner({
      ...initialization(),
      'ATTP6': 'OK\r',
      'ATDPN': '6\r',
    });
    final monitor = DiagnosticsMonitor(
      telemetry: TelemetryRepository(store),
      transport: scanner,
      cancelAlarm: () async {},
      onAlert: (_, _, {bool severe = false}) async {},
    );
    final database = LocalDatabase(factory: databaseFactoryFfi);
    final app = AppController(
      database: database,
      store: store,
      auth: LocalAuthRepository(database),
      internet: InternetMonitor(),
      deviceNotifications: NotificationGateway(),
      healthModel: const UnconfiguredHealthModel(),
      monitor: monitor,
    );
    const vehicle = Vehicle(
      id: 'car-a',
      ownerId: LocalDatabase.guestOwnerId,
      plate: 'ABC123',
      make: 'Toyota',
      model: 'Corolla',
      year: 2020,
      mileage: 10000,
      scannerAddress: 'mock',
      protocolId: 'toyota-obd-protocol-6',
    );

    Future<void> settleScanner() => Future<void>.delayed(Duration.zero);

    Future<void> setLifecycle(AppLifecycleState state) {
      binding.handleAppLifecycleStateChanged(state);
      return settleScanner();
    }

    try {
      await app.vehicles.save(app.ownerId, vehicle);
      await setLifecycle(AppLifecycleState.resumed);
      await app.refresh();
      await settleScanner();
      expect(monitor.controller.ready, isTrue);
      expect(monitor.controller.selected?.address, vehicle.scannerAddress);
      expect(
        monitor.controller.selectedProtocolOption,
        same(VehicleProtocolCatalog.defaultOption),
      );
      expect(scanner.commands, contains('ATTP0'));
      expect(scanner.commands, isNot(contains('ATTP6')));

      await setLifecycle(AppLifecycleState.paused);
      expect(scanner.connected, isFalse, reason: monitor.controller.state);
      await setLifecycle(AppLifecycleState.resumed);
      expect(monitor.controller.ready, isTrue);

      await monitor.disconnect();
      await app.refresh();
      await setLifecycle(AppLifecycleState.paused);
      await setLifecycle(AppLifecycleState.resumed);
      expect(scanner.connected, isFalse);

      // A vehicle without an assigned reader must not use the previous one.
      await app.vehicles.save(
        app.ownerId,
        Vehicle.create(
          ownerId: app.ownerId,
          plate: 'DEF456',
          make: 'Toyota',
          model: 'Yaris',
          year: 2021,
          mileage: 10000,
        ),
      );
      await app.refresh();
      await app.selectVehicle(
        app.vehicleList.singleWhere((item) => item.id != vehicle.id).id,
      );
      await settleScanner();
      expect(monitor.controller.selected, isNull);
      expect(scanner.connected, isFalse);

      await app.selectVehicle(vehicle.id);
      await settleScanner();
      expect(monitor.controller.ready, isTrue);
    } finally {
      await monitor.unbind();
      app.dispose();
      await settleScanner();
      FlutterForegroundTask.resetStatic();
      messenger.setMockMethodCallHandler(service, null);
      messenger.setMockMethodCallHandler(preferences, null);
    }
  });

  test(
    'only measured supported readings enter telemetry/model input',
    () async {
      final repository = TelemetryRepository(_MemoryStore());
      final time = DateTime.utc(2026, 10, 29);
      expect(
        await repository.saveReading(
          1,
          'car-a',
          'rpm',
          ObdReading(900, 'rpm', time),
        ),
        isTrue,
      );
      for (final reading in [
        ObdReading(null, 'km', time, unsupported: true),
        ObdReading(0, 'km', time, supportUnknown: true),
        ObdReading(0, 'km', time, error: 'NO DATA'),
        ObdReading(double.nan, 'km', time),
      ]) {
        expect(
          await repository.saveReading(1, 'car-a', 'odometer', reading),
          isFalse,
        );
      }
      final samples = await repository.samples(1, 'car-a');
      expect(samples, hasLength(1));
      expect(samples.single.metric, 'rpm');
      expect(samples.single.value, 900);
    },
  );

  test(
    'telemetry and fault history stay scoped to account and vehicle',
    () async {
      final repository = TelemetryRepository(_MemoryStore());
      final first = DateTime.utc(2026, 10, 29);
      await repository.saveReading(
        1,
        'car-a',
        'rpm',
        ObdReading(900, 'rpm', first),
      );
      await repository.saveReading(
        1,
        'car-b',
        'rpm',
        ObdReading(1500, 'rpm', first),
      );
      await repository.saveReading(
        2,
        'car-b',
        'rpm',
        ObdReading(1200, 'rpm', first),
      );
      expect((await repository.samples(1, 'car-a')).single.value, 900);
      expect((await repository.samples(1, 'car-b')).single.value, 1500);
      await repository.saveDtcs(1, 'car-a', ['p0300', 'P0300'], first);
      await repository.saveDtcs(
        1,
        'car-a',
        [],
        first.add(const Duration(minutes: 1)),
      );
      expect(await repository.samples(2, 'car-a'), isEmpty);
      expect(await repository.faultHistory(2, 'car-a'), isEmpty);
      expect((await repository.faultHistory(1, 'car-a')).last.codes, ['P0300']);
      expect((await repository.latestFaults(1, 'car-a'))!.codes, isEmpty);
      expect(
        () => repository.saveDtcs(1, 'car-a', ['garbage'], first),
        throwsArgumentError,
      );
    },
  );

  test('real Mode 03 frames are parsed before local severity translation', () {
    final codes = ObdParser.dtcs('43 02 02 17 05 24\r>', can: true);
    expect(codes, ['P0217', 'P0524']);
    expect(codes.map(DtcCatalog.lookup).every((fault) => fault.severe), isTrue);
    expect(DtcCatalog.lookup('P0300').severe, isTrue);
    expect(DtcCatalog.lookup('P1999').description, contains('not available'));
    expect(DtcCatalog.lookup('P1999').severe, isFalse);
    expect(
      () => ObdParser.dtcs('43 02 02 17\r>', can: true),
      throwsA(isA<ObdFailure>()),
    );
  });

  test('Task 4 default never fabricates a model score or prediction', () async {
    final repository = TelemetryRepository(_MemoryStore());
    await repository.saveReading(
      1,
      'car-a',
      'rpm',
      ObdReading(900, 'rpm', DateTime.utc(2026)),
    );
    final result = await HealthRepository(repository)
        .evaluate(1, 'car-a', mileage: 120000);
    expect(result.state, HealthState.modelNotConfigured);
    expect(result.message, contains('AI model not configured'));
    expect(result.sampleCount, 1);
    expect(result.mileage, 120000);
    expect(result.findings, isEmpty);
    expect(result.generatedAt, isNull);
    expect(result.modelId, isNull);
  });
  test('customer monitor persists actual scanner data and deduplicates unchanged alerts', () async {
    final repository = TelemetryRepository(_MemoryStore());
    final alerts = <bool>[];
    final scanner = MockScanner({...initialization(), '03': '43 01 02 17\r'});
    final monitor = DiagnosticsMonitor(
      telemetry: repository,
      transport: scanner,
      backgroundWorker: true,
      cancelAlarm: () async {},
      onAlert: (title, body, {bool severe = false}) async {
        alerts.add(severe);
      },
    );
    await monitor.bind(
      ownerId: 1,
      vehicleId: 'car-a',
      scannerAddress: 'mock',
      scannerName: 'Mock ELM',
    );
    await monitor.connectSaved();
    expect(monitor.controller.ready, isTrue);
    await monitor.controller.poll();
    await monitor.retrieveDtcs();
    await monitor.retrieveDtcs();
    await monitor.unbind();
    expect(
      (await repository.samples(1, 'car-a')).map((sample) => sample.metric),
      contains('rpm'),
    );
    expect((await repository.latestFaults(1, 'car-a'))!.codes, ['P0217']);
    expect(alerts, [true]);
    expect(scanner.connected, isFalse);
    monitor.dispose();
  });
  test(
    'a queued old fault may persist but cannot alert after unbind begins',
    () async {
      final store = _GatedFaultStore();
      final repository = TelemetryRepository(store);
      final alerts = <bool>[];
      final monitor = DiagnosticsMonitor(
        telemetry: repository,
        transport: MockScanner({...initialization(), '03': '43 01 02 17\r'}),
        backgroundWorker: true,
        cancelAlarm: () async {},
        onAlert: (_, _, {bool severe = false}) async {
          alerts.add(severe);
        },
      );
      await monitor.bind(
        ownerId: 1,
        vehicleId: 'car-a',
        scannerAddress: 'mock',
        scannerName: 'Mock ELM',
      );
      await monitor.connectSaved();
      // Deliberately use the controller: the public scan method now awaits saving.
      await monitor.controller.retrieveDtcs();
      await store.started.future;
      final clearing = monitor.unbind();
      expect(monitor.boundOwnerId, isNull);
      expect(monitor.boundVehicleId, isNull);
      store.release.complete();
      await clearing;
      expect(alerts, isEmpty);
      expect((await repository.latestFaults(1, 'car-a'))!.codes, ['P0217']);
      expect(monitor.controller.selected, isNull);
      expect(monitor.controller.devices, isEmpty);
      expect(monitor.controller.records, isEmpty);
      expect(monitor.elmVerified, isFalse);
      expect(monitor.ecuVerified, isFalse);
      monitor.dispose();
    },
  );

  test(
    'foreground stop waits for worker drain acknowledgement before native stop',
    () async {
      const channel = MethodChannel('flutter_foreground_task/methods');
      const preferences = MethodChannel(
        'plugins.flutter.io/shared_preferences',
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var running = false;
      final shutdownRequested = Completer<String>();
      final events = <String>[];
      messenger.setMockMethodCallHandler(
        preferences,
        (call) async => call.method == 'getAll' ? <String, Object>{} : true,
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'isRunningService') return running;
        if (call.method == 'sendData') {
          final data = call.arguments as Map;
          if (data['action'] == 'shutdown' && !shutdownRequested.isCompleted) {
            events.add('shutdownRequested');
            shutdownRequested.complete(data['token'] as String);
          }
          return null;
        }
        if (call.method == 'stopService') {
          events.add('nativeStop');
          running = false;
        }
        return null;
      });
      final monitor = DiagnosticsMonitor(
        telemetry: TelemetryRepository(_MemoryStore()),
        transport: MockScanner({}),
        cancelAlarm: () async {},
        onAlert: (_, _, {bool severe = false}) async {},
      );
      try {
        await monitor.bind(
          ownerId: 1,
          vehicleId: 'car-a',
          scannerAddress: 'mock',
          scannerName: 'Mock ELM',
        );
        running = true;
        final stopping = monitor.stopBackground();
        final token = await shutdownRequested.future;
        expect(events, ['shutdownRequested']);
        // Wrong/stale acknowledgements must not release native shutdown.
        for (final callback in List.of(FlutterForegroundTask.dataCallbacks)) {
          callback({'shutdownAck': 'old-token'});
        }
        await Future<void>.delayed(Duration.zero);
        expect(events, ['shutdownRequested']);
        for (final callback in List.of(FlutterForegroundTask.dataCallbacks)) {
          callback({'shutdownAck': token});
        }
        await stopping;
        expect(events, ['shutdownRequested', 'nativeStop']);
        expect(monitor.controller.busy, isFalse);
        expect(monitor.backgroundEnabled, isFalse);
        await monitor.unbind();
      } finally {
        monitor.dispose();
        FlutterForegroundTask.resetStatic();
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(preferences, null);
      }
    },
  );

  test(
    'background opt-in survives relaunch and opt-out survives the next one',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const service = MethodChannel('flutter_foreground_task/methods');
      const preferences = MethodChannel(
        'plugins.flutter.io/shared_preferences',
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final savedPreferences = <String, Object?>{};
      messenger.setMockMethodCallHandler(preferences, (call) async {
        if (call.method == 'getAll') return savedPreferences;
        final args = call.arguments as Map;
        final key = args['key'] as String;
        if (call.method == 'setString') savedPreferences[key] = args['value'];
        if (call.method == 'remove') savedPreferences.remove(key);
        return true;
      });
      var running = false;
      var starts = 0;
      messenger.setMockMethodCallHandler(service, (call) async {
        switch (call.method) {
          case 'checkNotificationPermission':
            return NotificationPermission.granted.index;
          case 'isRunningService':
            return running;
          case 'startService':
            running = true;
            starts++;
          case 'stopService':
            running = false;
          case 'sendData':
            final data = call.arguments as Map;
            for (final callback in List.of(
              FlutterForegroundTask.dataCallbacks,
            )) {
              callback({'shutdownAck': data['token']});
            }
        }
        return null;
      });

      const owner = LocalDatabase.guestOwnerId;
      const monitored = Vehicle(
        id: 'monitored',
        ownerId: owner,
        plate: 'ABC123',
        make: 'Toyota',
        model: 'Corolla',
        year: 2020,
        mileage: 10000,
        scannerAddress: 'mock',
      );
      final store = _MemoryStore();
      final vehicles = LocalVehicleRepository(store);
      await vehicles.save(
        owner,
        const Vehicle(
          id: 'other',
          ownerId: owner,
          plate: 'DEF456',
          make: 'Toyota',
          model: 'Corolla',
          year: 2020,
          mileage: 10000,
        ),
      );
      await vehicles.save(owner, monitored);
      final apps = <AppController>[];
      AppController open() {
        final database = LocalDatabase(
          factory: databaseFactoryFfi,
          path: inMemoryDatabasePath,
        );
        final app = AppController(
          database: database,
          store: store,
          auth: LocalAuthRepository(database),
          internet: InternetMonitor(),
          deviceNotifications: NotificationGateway(),
          healthModel: const UnconfiguredHealthModel(),
          monitor: DiagnosticsMonitor(
            telemetry: TelemetryRepository(store),
            transport: MockScanner(initialization()),
            cancelAlarm: () async {},
            onAlert: (_, _, {bool severe = false}) async {},
          ),
        );
        apps.add(app);
        return app;
      }

      try {
        final first = open();
        await first.signedIn();
        await first.selectVehicle(monitored.id);
        first.diagnostics.controller.ready = true;
        await first.diagnostics.startBackground();
        expect(first.diagnostics.backgroundRequested, isTrue);
        expect(starts, 1);
        await first.diagnostics.unbind();
        expect(running, isFalse);

        final second = open();
        final restored = Completer<void>();
        second.diagnostics.addListener(() {
          if (second.diagnostics.backgroundEnabled &&
              !second.diagnostics.backgroundChanging &&
              !restored.isCompleted) {
            restored.complete();
          }
        });
        await second.signedIn();
        expect(second.selectedVehicle?.id, monitored.id);
        expect(second.diagnostics.backgroundRequested, isTrue);
        await restored.future.timeout(const Duration(seconds: 3));
        expect(starts, 2);
        await second.diagnostics.stopBackground();
        expect(running, isFalse);
        expect(second.diagnostics.backgroundRequested, isFalse);

        final third = open();
        await third.signedIn();
        await third.selectVehicle(monitored.id);
        expect(third.diagnostics.backgroundRequested, isFalse);
        expect(starts, 2);
      } finally {
        for (final app in apps) {
          app.dispose();
        }
        FlutterForegroundTask.resetStatic();
        messenger.setMockMethodCallHandler(service, null);
        messenger.setMockMethodCallHandler(preferences, null);
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  test('closing the worker SQLite handle leaves the app handle usable', () async {
    sqfliteFfiInit();
    const owner = LocalDatabase.guestOwnerId;
    const preferences = MethodChannel('plugins.flutter.io/shared_preferences');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      preferences,
      (_) async => {
        'flutter.com.pravera.flutter_foreground_task.prefs.${DiagnosticsMonitor.bindingKey}':
            jsonEncode({'ownerId': owner, 'vehicleId': 'car-a'}),
      },
    );
    final directory = await Directory.systemTemp.createTemp('carcare_monitor_');
    final originalFactory = databaseFactoryOrNull;
    final originalPath = await databaseFactoryFfi.getDatabasesPath();
    databaseFactoryOrNull = databaseFactoryFfi;
    await databaseFactoryFfi.setDatabasesPath(directory.path);
    final app = LocalDatabase();
    final worker = CarCareDiagnosticsTask();
    final now = DateTime.now();
    try {
      final appHandle = await app.database;
      await worker.onStart(now, TaskStarter.developer);
      await worker.onDestroy(now, false);
      expect(appHandle.isOpen, isTrue);
      final store = SqliteRecordStore(app);
      await store.put(owner, 'test', 'row', {'ok': true});
      expect((await store.list(owner, 'test')).single['ok'], isTrue);
    } finally {
      await worker.onDestroy(now, false);
      await app.close();
      await databaseFactoryFfi.setDatabasesPath(originalPath);
      databaseFactoryOrNull = originalFactory;
      messenger.setMockMethodCallHandler(preferences, null);
      await directory.delete(recursive: true);
    }
  });
}
