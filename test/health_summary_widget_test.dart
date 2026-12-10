import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:carcare_mobileapp/app/app_controller.dart';
import 'package:carcare_mobileapp/core/connectivity/internet_monitor.dart';
import 'package:carcare_mobileapp/core/notifications/notification_gateway.dart';
import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/health/health_model.dart';
import 'package:carcare_mobileapp/features/health/health_screen.dart';
import 'package:carcare_mobileapp/features/health/qwen_health_model.dart';
import 'package:carcare_mobileapp/features/health/qwen_runtime.dart';
import 'package:carcare_mobileapp/features/health/vehicle_chat_contract.dart';
import 'package:carcare_mobileapp/features/settings/preferences.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:carcare_mobileapp/l10n/locale_controller.dart';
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

class _SummaryRuntime implements QwenRuntime {
  static const answer =
      'RPM is missing; no current measurement can be inferred. FUEL is missing; no current measurement can be inferred. Recorded mileage: 12000 km. Recorded at: timestamp unavailable. These records cannot establish current vehicle health.';
  int calls = 0;
  int loadCalls = 0;
  bool _loaded = false;
  Completer<void>? loadGate;
  Completer<void>? generationGate;
  @override
  Future<QwenRuntimeStatus> status() async => QwenRuntimeStatus(
    supported: true,
    loaded: _loaded,
    modelId: VehicleChatContract.modelId,
  );
  @override
  Future<QwenRuntimeStatus> load() async {
    loadCalls++;
    await loadGate?.future;
    _loaded = true;
    return status();
  }

  @override
  Future<String> generate({
    required String prompt,
    required String requestId,
    int maxTokens = 128,
  }) async {
    calls++;
    await generationGate?.future;
    return jsonEncode({
      'answer': answer,
      'intent': 'reading',
      'focus': null,
      'evidence_ids': [],
      'needs_clarification': false,
    });
  }

  @override
  Future<void> cancel([String? requestId]) async {}
  @override
  Future<void> unload() async {
    _loaded = false;
  }
}

Future<AppController> _fixture({
  bool vehicle = true,
  HealthModel? healthModel,
}) async {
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
    healthModel: healthModel ?? const UnconfiguredHealthModel(),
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
  testWidgets(
    'Page loads the model automatically but waits for a generated summary',
    (tester) async {
      final runtime = _SummaryRuntime()
        ..loadGate = Completer<void>()
        ..generationGate = Completer<void>();
      final app = await _fixture(
        healthModel: QwenHealthModel(
          runtime: runtime,
          readAsset: (path) async => File(path).readAsStringSync(),
        ),
      );
      await tester.pumpWidget(MaterialApp(home: HealthScreen(app: app)));
      await tester.pump();
      expect(runtime.loadCalls, 1);
      expect(runtime.calls, 0);
      expect(find.text('Loading model…'), findsOneWidget);
      final narrative = find.byKey(const ValueKey('health_narrative'));
      expect(narrative, findsNothing);
      runtime.loadGate!.complete();
      await tester.pumpAndSettle();
      expect(narrative, findsNothing);
      expect(find.text('Last valid telemetry: not recorded'), findsNothing);
      await tester.tap(find.text('Generate'));
      await tester.pump();
      expect(runtime.calls, 1);
      expect(runtime.loadCalls, 1);
      expect(narrative, findsNothing);
      expect(find.text('CarCare response'), findsNothing);
      runtime.generationGate!.complete();
      await tester.pumpAndSettle();
      expect(
        tester.widget<SelectableText>(narrative).data,
        _SummaryRuntime.answer,
      );
      expect(find.text('Last valid telemetry: not recorded'), findsOneWidget);
      expect(find.text('Generate / Refresh'), findsOneWidget);
      expect(find.textContaining('Attention level:'), findsNothing);
      expect(find.byType(ExpansionTile, skipOffstage: false), findsNothing);
      expect(
        find.text('Scanner disconnected · saved history only'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('Send'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Model status'), findsNothing);
      expect(find.text('Load model'), findsNothing);
      expect(find.text('Unload model'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      app.dispose();
      await tester.pumpAndSettle();
    },
  );
  testWidgets(
    'Malay UI shows the generated answer rather than a fixed summary',
    (tester) async {
      final previousLocale = CarCareLocale.tag;
      CarCareLocale.set('ms_MY');
      addTearDown(() => CarCareLocale.set(previousLocale));
      final app = await _fixture(
        healthModel: QwenHealthModel(
          runtime: _SummaryRuntime(),
          readAsset: (path) async => File(path).readAsStringSync(),
        ),
      );
      await tester.pumpWidget(MaterialApp(home: HealthScreen(app: app)));
      await tester.pumpAndSettle();
      final narrative = find.byKey(const ValueKey('health_narrative'));
      expect(narrative, findsNothing);
      await tester.tap(find.text(CarCareLocale.text('Generate')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SelectableText>(narrative).data,
        _SummaryRuntime.answer,
      );
      expect(
        find.text(CarCareLocale.messages.healthTranslationUnavailable),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      app.dispose();
      await tester.pumpAndSettle();
    },
  );
  testWidgets('failed refresh leaves no AI summary and offers a retry', (
    tester,
  ) async {
    final runtime = _SummaryRuntime();
    final app = await _fixture(
      healthModel: QwenHealthModel(
        runtime: runtime,
        readAsset: (path) async => File(path).readAsStringSync(),
      ),
    );
    await tester.pumpWidget(MaterialApp(home: HealthScreen(app: app)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Generate'));
    await tester.pumpAndSettle();
    final narrative = find.byKey(const ValueKey('health_narrative'));
    expect(narrative, findsOneWidget);
    final refresh = Completer<void>();
    runtime.generationGate = refresh;
    await tester.tap(find.text('Generate / Refresh'));
    await tester.pump();
    expect(runtime.calls, 2);
    expect(narrative, findsNothing);
    refresh.completeError(const FormatException('Invalid model output'));
    await tester.pumpAndSettle();
    expect(narrative, findsNothing);
    expect(find.text('Last valid telemetry: not recorded'), findsNothing);
    expect(
      find.text(
        'Model inference was unavailable or returned an invalid explanation. Try again or review the recorded details.',
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Generate'))
          .onPressed,
      isNotNull,
    );
    await tester.pumpWidget(const SizedBox());
    app.dispose();
    await tester.pumpAndSettle();
  });
  testWidgets('summary has no RPM replay button even with recorded telemetry', (
    tester,
  ) async {
    final app = await _fixture();
    final vehicle = app.selectedVehicle!;
    final at = DateTime.now();
    for (final sample in [
      TelemetrySample(
        id: 'rpm',
        vehicleId: vehicle.id,
        metric: 'rpm',
        value: 850,
        unit: 'rpm',
        timestamp: at,
      ),
      TelemetrySample(
        id: 'fuel',
        vehicleId: vehicle.id,
        metric: 'fuel',
        value: 42,
        unit: '%',
        timestamp: at,
      ),
    ]) {
      await app.store.put(
        1,
        'telemetry',
        sample.id,
        sample.toMap(),
        vehicleId: vehicle.id,
      );
    }
    await tester.pumpWidget(MaterialApp(home: HealthScreen(app: app)));
    await tester.pumpAndSettle();
    final narrative = find.byKey(const ValueKey('health_narrative'));
    expect(narrative, findsNothing);
    await tester.tap(find.text('Generate'));
    await tester.pumpAndSettle();
    expect(narrative, findsNothing);
    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('Send'), findsOneWidget);
    expect(find.text('Recorded RPM replay and facts'), findsNothing);
    expect(find.byType(ExpansionTile, skipOffstage: false), findsNothing);
    await tester.pumpWidget(const SizedBox());
    app.dispose();
    await tester.pumpAndSettle();
  });
  testWidgets(
    'vehicle chat has no delete controls and resets visited vehicles on exit',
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
      expect(find.text('Clear Chat'), findsNothing);
      expect(find.byTooltip('Delete message'), findsNothing);
      expect(find.byIcon(Icons.delete_outline), findsNothing);
      expect(find.byIcon(Icons.delete_sweep_outlined), findsNothing);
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
      expect(await app.assistant.history(1, vehicle), hasLength(3));
      await app.assistant.chats.append(1, other.id, 'user', 'Second vehicle');
      expect(find.text('Only the first vehicle'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(await app.assistant.history(1, vehicle), isEmpty);
      expect(await app.assistant.history(1, other.id), isEmpty);
      app.dispose();
      await tester.pumpAndSettle();
    },
  );
  testWidgets('back navigation resets chat on every visit', (tester) async {
    final app = await _fixture();
    final vehicle = app.selectedVehicle!.id;
    final other = app.vehicleList.firstWhere((v) => v.id != vehicle);
    await app.assistant.chats.append(1, other.id, 'user', 'Unrelated chat');
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(builder: (_) => HealthScreen(app: app)),
              ),
              child: const Text('Open summary'),
            ),
          ),
        ),
      ),
    );
    for (var visit = 0; visit < 2; visit++) {
      await tester.tap(find.text('Open summary'));
      await tester.pumpAndSettle();
      expect(await app.assistant.history(1, vehicle), isEmpty);
      await app.assistant.chat(1, vehicle, 'What is my fuel level?');
      expect(await app.assistant.history(1, vehicle), hasLength(2));
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(await app.assistant.history(1, vehicle), isEmpty);
    }
    expect(await app.assistant.history(1, other.id), hasLength(1));
    await tester.pumpWidget(const SizedBox());
    app.dispose();
    await tester.pumpAndSettle();
  });
  testWidgets('leaving during a reply does not restore cleared chat', (
    tester,
  ) async {
    final runtime = _SummaryRuntime()..generationGate = Completer<void>();
    final app = await _fixture(
      healthModel: QwenHealthModel(
        runtime: runtime,
        readAsset: (path) async => File(path).readAsStringSync(),
      ),
    );
    final vehicle = app.selectedVehicle!.id;
    await tester.pumpWidget(MaterialApp(home: HealthScreen(app: app)));
    await tester.pumpAndSettle();
    final input = find.byWidgetPredicate(
      (w) =>
          w is TextField && w.decoration?.labelText == 'Ask about this vehicle',
    );
    await tester.scrollUntilVisible(
      input,
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(input, 'What is my fuel level?');
    await tester.ensureVisible(find.text('Send'));
    await tester.tap(find.text('Send'));
    // Pump without settling: the response remains pending until after exit.
    for (var i = 0; i < 30 && runtime.calls == 0; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(runtime.calls, 1);
    expect(await app.assistant.history(1, vehicle), hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    runtime.generationGate!.complete();
    await tester.pumpAndSettle();
    expect(await app.assistant.history(1, vehicle), isEmpty);
    expect(tester.takeException(), isNull);
    app.dispose();
    await tester.pumpAndSettle();
  });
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
