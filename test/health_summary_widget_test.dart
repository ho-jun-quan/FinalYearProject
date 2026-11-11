import 'package:carcare_mobileapp/app/app_controller.dart';
import 'package:carcare_mobileapp/core/connectivity/internet_monitor.dart';
import 'package:carcare_mobileapp/core/notifications/notification_gateway.dart';
import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/health/health_model.dart';
import 'package:carcare_mobileapp/features/health/health_screen.dart';
import 'package:carcare_mobileapp/features/settings/preferences.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'mock_scanner.dart';
import 'support/memory_record_store.dart';

class _Auth implements AuthRepository {
  @override
  Account? get currentUser =>
      const Account(id: 1, name: 'Owner', email: 'owner@example.com');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<AppController> _fixture({bool vehicle = true}) async {
  final store = MemoryRecordStore();
  final app = AppController(
    database: LocalDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    ),
    store: store,
    auth: _Auth(),
    internet: InternetMonitor(),
    deviceNotifications: NotificationGateway(),
    healthModel: const UnconfiguredHealthModel(),
    monitor: DiagnosticsMonitor(
      telemetry: TelemetryRepository(store),
      onAlert: (title, body, {bool severe = false}) async {},
      transport: MockScanner({}),
      backgroundWorker: true,
      cancelAlarm: () async {},
    ),
  );
  app.prefs = const AppPreferences(notifications: false);
  if (vehicle) {
    for (final id in ['one', 'two']) {
      await app.vehicles.save(
        1,
        Vehicle(
          id: id,
          ownerId: 1,
          plate: 'ABC$id',
          make: 'Proton',
          model: 'Saga',
          year: 2020,
          mileage: 12000,
        ),
      );
    }
    app.vehicleList = await app.vehicles.list(1);
    app.selectedVehicle = app.vehicleList.first;
  }
  return app;
}

void main() {
  setUpAll(sqfliteFfiInit);
  testWidgets('summary shows missing timestamp, safe sections, and refresh', (
    tester,
  ) async {
    final app = await _fixture();
    await tester.pumpWidget(MaterialApp(home: HealthScreen(app: app)));
    await tester.pumpAndSettle();
    expect(find.text('AI Health Summary'), findsOneWidget);
    expect(find.text('Last valid telemetry: not recorded'), findsOneWidget);
    expect(find.text('Generate / Refresh'), findsOneWidget);
    expect(
      find.text('Scanner disconnected · saved history only'),
      findsOneWidget,
    );
    expect(find.textContaining('No valid telemetry'), findsOneWidget);
    await tester.tap(find.text('Generate / Refresh'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    app.dispose();
    await tester.pumpAndSettle();
  });
  testWidgets(
    'vehicle chat persists, clears, and isolates a different vehicle',
    (tester) async {
      final app = await _fixture();
      final vehicle = app.selectedVehicle!.id;
      await tester.pumpWidget(MaterialApp(home: HealthScreen(app: app)));
      await tester.pumpAndSettle();
      final input = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.labelText == 'Ask about this vehicle',
      );
      await tester.scrollUntilVisible(
        input,
        400,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(input, 'What is my fuel level?');
      await tester.ensureVisible(find.text('Send'));
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(await app.assistant.history(1, vehicle), hasLength(2));
      await tester.scrollUntilVisible(
        find.text('Clear Chat'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Clear Chat'));
      await tester.pumpAndSettle();
      expect(await app.assistant.history(1, vehicle), isEmpty);
      await app.assistant.chats.append(
        1,
        vehicle,
        'user',
        'Only the first vehicle',
      );
      final other = app.vehicleList.firstWhere((v) => v.id != vehicle);
      await app.selectVehicle(other.id);
      await tester.pumpAndSettle();
      expect(await app.assistant.history(1, other.id), isEmpty);
      expect(await app.assistant.history(1, vehicle), hasLength(1));
      expect(find.text('Only the first vehicle'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      app.dispose();
      await tester.pumpAndSettle();
    },
  );
  testWidgets('no vehicle disables generation and chat', (tester) async {
    final app = await _fixture(vehicle: false);
    await tester.pumpWidget(MaterialApp(home: HealthScreen(app: app)));
    await tester.pumpAndSettle();
    expect(
      find.text('Add or select a vehicle to view its health summary.'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Generate'))
          .onPressed,
      isNull,
    );
    await tester.pumpWidget(const SizedBox());
    app.dispose();
    await tester.pumpAndSettle();
  });
}
