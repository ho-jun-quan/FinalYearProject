import 'package:carcare_mobileapp/models/protocol_selection_store.dart';
import 'package:carcare_mobileapp/models/obd_vehicle_profile.dart';
import 'package:carcare_mobileapp/bluetooth/transport.dart';
import 'package:carcare_mobileapp/models/vehicle_protocol_catalog.dart';
import 'package:carcare_mobileapp/models/vehicle_protocol_option.dart';
import 'package:carcare_mobileapp/ui/debug_controller.dart';
import 'package:carcare_mobileapp/ui/protocol_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mock_scanner.dart';

class ConnectCountingScanner extends MockScanner {
  ConnectCountingScanner() : super(initialization()) {
    connected = false;
  }
  int connectCalls = 0;
  @override
  Future<void> connect(ScannerDevice device) async {
    connectCalls++;
    await super.connect(device);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final catalog = VehicleProtocolCatalog.values;

  test(
    'picker catalog contains only the Proton Universal and EMS700 profiles',
    () {
      expect(catalog.map((p) => p.brand), everyElement('Proton'));
      expect(catalog.map((p) => p.name), ['OBD-II / EOBD', 'EMS700 ECU']);
      expect(catalog.where((p) => p.supported), hasLength(2));
      expect(VehicleProtocolCatalog.defaultOption, same(catalog.first));
      expect(catalog.first.description, 'Universal');
      expect(catalog.first.connectionConfig, OBDProfileConfig.genericAuto);
      final ems700 = catalog.singleWhere((p) => p.name == 'EMS700 ECU');
      expect(ems700.sourceHeader, '8101F1');
      expect(ems700.sourceCheckCommand, '2210AD');
      expect(ems700.sourceInitSequence, contains('ATFI\r\n81'));
      expect(ems700.connectionConfig, OBDProfileConfig.protonEms700CarScanner);
    },
  );

  test(
    'unavailable custom selection never opens a socket or falls back',
    () async {
      final scanner = ConnectCountingScanner();
      final controller = DebugController(scanner);
      final ems = VehicleProtocolCatalog.allOptions.singleWhere(
        (p) => p.name == 'EMS400 ECU',
      );
      await controller.selectProtocolOption(ems);
      await controller.connect(
        const ScannerDevice('mock', 'ELM', paired: true),
      );
      expect(controller.selectedProtocolOption, ems);
      expect(controller.canConnectProfile, isFalse);
      expect(controller.canRunDiagnostics, isFalse);
      expect(scanner.connected, isFalse);
      expect(scanner.connectCalls, 0);
      expect(scanner.commands, isEmpty);
      expect(controller.error, contains('software decoder'));
      controller.dispose();
    },
  );

  test(
    'selection store uses stable ID and survives store recreation',
    () async {
      String? saved;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(ProtocolSelectionStore.channel, (
        call,
      ) async {
        if (call.method == 'write') {
          saved = (call.arguments as Map)['id'] as String;
        }
        return call.method == 'read' ? saved : null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          ProtocolSelectionStore.channel,
          null,
        ),
      );
      await ProtocolSelectionStore().write(catalog.first.id);
      expect(await ProtocolSelectionStore().read(), catalog.first.id);
    },
  );

  test('changing catalog IDs on the same reader reconnects once', () async {
    final scanner = ConnectCountingScanner();
    final controller = DebugController(scanner);
    const device = ScannerDevice('mock', 'ELM', paired: true);
    await controller.connect(device);
    await controller.disconnect();
    final otherGenericOption = VehicleProtocolCatalog.allOptions.firstWhere(
      (p) => p.brand == 'Toyota' && p.name == 'OBD-II / EOBD',
    );
    await controller.selectProtocolOption(otherGenericOption);
    expect(scanner.connectCalls, 2);
    expect(controller.selectedProtocolOption, otherGenericOption);
    await controller.selectProtocolOption(otherGenericOption);
    expect(scanner.connectCalls, 2);
    await controller.disconnect();
    controller.dispose();
  });

  Future<void> open(WidgetTester tester, {String? selectedId}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<VehicleProtocolOption>(
                  builder: (_) => VehicleProtocolSelector(
                    options: catalog,
                    selectedId: selectedId,
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Universal is on the main page; search only filters Proton profiles',
    (tester) async {
      final universal = VehicleProtocolCatalog.defaultOption;
      await open(tester, selectedId: universal.id);
      final universalTile = find.byKey(
        ValueKey('protocol_option_${universal.id}'),
      );
      expect(universalTile, findsOneWidget);
      expect(tester.widget<ListTile>(universalTile).selected, isTrue);
      expect(find.text('Toyota'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('EMS700 ECU'), findsNothing);
      expect(
        tester.getTopLeft(universalTile).dy,
        lessThan(tester.getTopLeft(find.text('Proton')).dy),
      );

      await tester.tap(find.text('Proton'));
      await tester.pumpAndSettle();
      expect(universalTile, findsNothing);
      expect(find.text('EMS700 ECU'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsNothing);
      final profiles = find.byKey(const ValueKey('protocol_profile_search'));
      await tester.enterText(profiles, '  ems700  eCu ');
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('EMS700 ECU'), findsOneWidget);
      await tester.enterText(profiles, 'EMS700 unmatched');
      await tester.pump(const Duration(milliseconds: 499));
      expect(find.text('EMS700 ECU'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text('No matching profiles'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('EMS700 ECU'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(universalTile, findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    },
  );

  testWidgets(
    'cancel keeps selector open; apply returns and selected check survives reopen',
    (tester) async {
      final ems = catalog.singleWhere((p) => p.name == 'EMS700 ECU');
      await open(tester, selectedId: ems.id);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      await tester.tap(find.text('Proton'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      await tester.tap(find.text('EMS700 ECU'));
      await tester.pumpAndSettle();
      expect(find.text('Apply selected profile?'), findsOneWidget);
      expect(find.textContaining('via ELM327'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('EMS700 ECU'), findsOneWidget);
      await tester.tap(find.text('EMS700 ECU'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Open'), findsOneWidget);
      expect(find.byType(VehicleProtocolSelector), findsNothing);
    },
  );
}
