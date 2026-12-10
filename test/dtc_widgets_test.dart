import 'package:carcare_mobileapp/app/app_controller.dart';
import 'package:carcare_mobileapp/core/connectivity/internet_monitor.dart';
import 'package:carcare_mobileapp/core/notifications/notification_gateway.dart';
import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/dtc_catalog.dart';
import 'package:carcare_mobileapp/features/diagnostics/dtc_widgets.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance_screens.dart';
import 'package:carcare_mobileapp/features/maintenance/derived_maintenance.dart';
import 'package:carcare_mobileapp/features/customer/customer_shell.dart';
import 'package:carcare_mobileapp/features/settings/notifications.dart';
import 'package:carcare_mobileapp/features/diagnostics/dtc_presentation.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:carcare_mobileapp/obd/dtc_scan.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'mock_scanner.dart';
import 'support/memory_record_store.dart';

void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(DtcCatalog.load);
  test('legacy presentation keeps safety warnings and raw metadata intact', () {
    const raw =
        'P1999 · Unknown fault\nExplanation\nSystem: Unknown\nSeverity: Undetermined\nDriving recommendation: Unknown fault: severity and driving safety are undetermined.\nSource: Reference\nStatus: pending\n\n';
    final notification = AppNotification.fromJson({
      'id': 'legacy',
      'title': 'Vehicle fault reported',
      'body': raw,
      'createdAt': '2025-01-01T00:00:00Z',
    });
    expect(notification.displayBody, contains('Unknown fault: severity'));
    expect(notification.displayBody, isNot(contains('Source:')));
    expect(notification.displayBody, isNot(contains('Status:')));
    expect(notification.displayBody.endsWith('\n'), isFalse);
    expect(notification.toJson()['body'], raw);
    expect(
      dtcSummaryText(
        'Driving recommendation: Stop safely.\nStatus: confirmed',
        critical: true,
      ),
      'Stop safely.',
    );
    expect(
      dtcSummaryTitle('Critical fault warning (pending)'),
      'Critical fault warning',
    );
    expect(dtcSeverityColor('Severity: Medium'), Colors.orange);
    expect(
      DtcCatalog.lookup('P0217').metadataText,
      contains('Driving recommendation:'),
    );
    expect(DtcCatalog.lookup('P0217').metadataText, contains('Source:'));
  });

  testWidgets(
    'Notifications/Service Intervals panel shows noncritical metadata and critical details on demand',
    (tester) async {
      final store = MemoryRecordStore();
      final database = LocalDatabase(
        factory: databaseFactoryFfi,
        path: inMemoryDatabasePath,
      );
      final telemetry = TelemetryRepository(store);
      final monitor = DiagnosticsMonitor(
        telemetry: telemetry,
        transport: MockScanner({}),
        backgroundWorker: true,
        cancelAlarm: () async {},
        onAlert: (_, _, {bool severe = false}) async {},
      );
      final app = AppController(
        database: database,
        store: store,
        auth: LocalAuthRepository(database),
        internet: InternetMonitor(),
        deviceNotifications: NotificationGateway(),
        monitor: monitor,
      );
      const vehicle = Vehicle(
        id: 'car',
        ownerId: 0,
        plate: 'ABC123',
        make: 'Proton',
        model: 'Saga',
        year: 2020,
        mileage: 1000,
      );
      app.selectedVehicle = vehicle;
      final value = DtcScan(
        statuses: {
          'P0217': {DtcStatus.pending},
          'P0133': {DtcStatus.confirmed},
          'B0051': {DtcStatus.confirmed},
          'P1999': {DtcStatus.permanent},
        },
        successfulScopes: {
          DtcStatus.confirmed,
          DtcStatus.pending,
          DtcStatus.permanent,
        },
      );
      await telemetry.saveDtcs(
        0,
        'car',
        value.codes,
        DateTime.utc(2026),
        scan: value,
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 2400);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(child: RecordedDtcList(app: app)),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('P0133'), findsOneWidget);
        expect(find.textContaining('B0051'), findsOneWidget);
        expect(find.textContaining('Status:'), findsNothing);
        expect(find.textContaining('Source:'), findsNothing);
        expect(find.textContaining('Driving recommendation:'), findsNothing);
        expect(
          find.textContaining('driving safety are undetermined'),
          findsOneWidget,
        );
        expect(find.textContaining('Severity: Critical'), findsWidgets);
        expect(find.textContaining('P0217'), findsOneWidget);
        expect(
          find.textContaining('Stop immediately when safe'),
          findsOneWidget,
        );
        await tester.tap(find.textContaining('P0217'));
        await tester.pumpAndSettle();
        expect(find.text('Diagnostic details'), findsOneWidget);
        expect(find.textContaining('P0217'), findsNWidgets(2));
        expect(
          find.textContaining('Engine Over Temperature Condition'),
          findsNWidgets(2),
        );
        expect(find.textContaining('Driving recommendation:'), findsOneWidget);
        expect(find.textContaining('Source:'), findsOneWidget);
        expect(find.textContaining('Status: pending'), findsOneWidget);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        final snapshot = await telemetry.latestScan(0, 'car');
        app.derivedMaintenance = DerivedMaintenanceItem.fromRecordedData(
          samples: [],
          faults: snapshot,
          history: [],
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: MaintenanceView(app: app)),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(RecordedDtcList), findsNothing);
        expect(find.text('Detected DTCs'), findsNothing);
        expect(find.text('Reset After Service'), findsNWidgets(4));
        expect(find.textContaining('Driving recommendation:'), findsNothing);
        expect(find.textContaining('Source:'), findsNothing);
        expect(find.textContaining('Status:'), findsNothing);
        const legacyBody =
            'P0133 · Historical technical description\nPlain explanation\nSystem: Exhaust\nSeverity: Medium\nDriving recommendation: Arrange inspection\nSource: Legacy\nStatus: confirmed';
        app.notifications = [
          AppNotification(
            id: 'old',
            title: 'Vehicle fault reported',
            body: legacyBody,
            createdAt: DateTime.utc(2025),
          ),
        ];
        await store.put(
          0,
          'notification',
          'old',
          app.notifications.single.toJson(),
        );
        await tester.pumpWidget(MaterialApp(home: CustomerShell(app: app)));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Notifications').last);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Historical technical description'),
          findsOneWidget,
        );
        expect(find.textContaining('Driving recommendation:'), findsNothing);
        expect(find.textContaining('Source:'), findsNothing);
        expect(find.textContaining('Status:'), findsNothing);
        expect(app.notifications.single.body, legacyBody);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        app.dispose();
        await database.close();
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      }
    },
  );
}
