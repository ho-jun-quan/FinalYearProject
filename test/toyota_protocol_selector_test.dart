import 'package:carcare_mobileapp/models/vehicle_protocol_catalog.dart';
import 'package:carcare_mobileapp/models/vehicle_protocol_option.dart';
import 'package:carcare_mobileapp/ui/protocol_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final protocol = VehicleProtocolCatalog.toyotaKwp5Baud;
  const protocolName = 'ISO 14230-4 KWP (5 baud init, 10.4 kbaud)';
  const profileSearchKey = ValueKey('protocol_profile_search');
  const vehicleTabKey = ValueKey('toyota_vehicle_profiles_tab');
  const protocolTabKey = ValueKey('toyota_obd_protocols_tab');

  Future<void> openSelector(
    WidgetTester tester, {
    String? selectedId,
    ValueChanged<VehicleProtocolOption?>? onSelected,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                final selected = await Navigator.of(context)
                    .push<VehicleProtocolOption>(
                      MaterialPageRoute(
                        builder: (_) => VehicleProtocolSelector(
                          options: VehicleProtocolCatalog.values,
                          selectedId: selectedId,
                        ),
                      ),
                    );
                onSelected?.call(selected);
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets('Toyota OBD tab contains and applies only the OBD protocol', (
    tester,
  ) async {
    VehicleProtocolOption? result;
    await openSelector(tester, onSelected: (selected) => result = selected);
    await tester.tap(find.text('Toyota'));
    await tester.pumpAndSettle();

    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 0);
    expect(find.text('OBD-II / EOBD'), findsOneWidget);
    expect(find.text(protocolName), findsNothing);
    expect(find.byTooltip('Toyota profile guide'), findsOneWidget);

    await tester.tap(find.byKey(protocolTabKey));
    await tester.pumpAndSettle();
    expect(find.text(protocolName), findsOneWidget);
    expect(find.text('OBD-II / EOBD'), findsNothing);
    expect(find.byType(ListTile), findsOneWidget);
    expect(find.byTooltip('Toyota profile guide'), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(profileSearchKey))
          .decoration!
          .hintText,
      'Search OBD protocols',
    );

    await tester.tap(find.text(protocolName));
    await tester.pumpAndSettle();
    expect(find.text('Apply selected profile?'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(protocolName),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.byType(VehicleProtocolSelector), findsOneWidget);

    await tester.tap(find.text(protocolName));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(result, same(protocol));
    expect(find.byType(VehicleProtocolSelector), findsNothing);
  });

  testWidgets('selected Toyota OBD protocol opens its tab with its checkmark', (
    tester,
  ) async {
    await openSelector(tester, selectedId: protocol.id);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    await tester.tap(find.text('Toyota'));
    await tester.pumpAndSettle();
    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 1);
    expect(
      find.descendant(
        of: find.byKey(ValueKey('protocol_option_${protocol.id}')),
        matching: find.byIcon(Icons.check_circle),
      ),
      findsOneWidget,
    );

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('protocol_brand_search')), findsOneWidget);
    await tester.tap(find.text('Toyota'));
    await tester.pumpAndSettle();
    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 1);
    expect(find.text(protocolName), findsOneWidget);
  });

  testWidgets(
    'Toyota tab changes clear searches and preserve brand navigation',
    (tester) async {
      await openSelector(tester);
      final brandSearch = find.byKey(const ValueKey('protocol_brand_search'));
      await tester.enterText(brandSearch, 'toy');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Toyota'));
      await tester.pumpAndSettle();
      final profileSearch = find.byKey(profileSearchKey);
      await tester.enterText(profileSearch, 'diesel 1cd-ftv');
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Corolla E110, E120 1CD-FTV'), findsOneWidget);

      await tester.enterText(profileSearch, 'unmatched pending search');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(protocolTabKey));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(profileSearch).controller!.text, isEmpty);
      expect(find.text(protocolName), findsOneWidget);

      await tester.enterText(profileSearch, '  kWp  unmatched-word ');
      await tester.pump(const Duration(milliseconds: 499));
      expect(find.text(protocolName), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text('No matching protocols'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(protocolName), findsOneWidget);

      await tester.enterText(profileSearch, '  KWP   5 bAuD ');
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(protocolName), findsOneWidget);
      await tester.tap(find.byKey(vehicleTabKey));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(profileSearch).controller!.text, isEmpty);
      expect(find.text('OBD-II / EOBD'), findsOneWidget);
      expect(find.byTooltip('Toyota profile guide'), findsOneWidget);
      expect(find.text(protocolName), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(brandSearch).controller!.text, 'toy');
      expect(find.text('Proton'), findsNothing);
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Proton'));
      await tester.pumpAndSettle();
      expect(find.byType(TabBar), findsNothing);
      expect(find.text('EMS700 ECU'), findsOneWidget);
      expect(tester.widget<TextField>(profileSearch).controller!.text, isEmpty);
    },
  );
}
