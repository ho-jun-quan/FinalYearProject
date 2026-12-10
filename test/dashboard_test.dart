import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:carcare_mobileapp/ui/dashboard.dart';
import 'package:carcare_mobileapp/models/protocol_selection_store.dart';

import 'mock_scanner.dart';
import 'proton_ems700_session_test.dart' show ems700Replies;

void configureView(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(900, 1800);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> connectScanner(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.tap(find.text('Scan / list'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Connect'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> flushConnectionCleanup(WidgetTester tester) async {
  // Stream subscription cancellation can finish on the real event loop. A
  // fake-time pump alone keeps the busy progress indicator animating forever.
  await tester.runAsync(() async {
    await Future<void>.delayed(Duration.zero);
  });
  await tester.pump();
}

Future<void> closeDashboard(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(() async {
    await Future<void>.delayed(Duration.zero);
  });
  await tester.pump();
}

void main() {
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          ProtocolSelectionStore.channel,
          (_) async => null,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ProtocolSelectionStore.channel, null);
  });
  testWidgets(
    'saved EMS700 profile connects, reads a sensor and retrieves Mode 18 DTCs',
    (tester) async {
      configureView(tester);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            ProtocolSelectionStore.channel,
            (call) async => call.method == 'read'
                ? 'proton-0db477896ae648f0a39b4a73c4488847'
                : null,
          );
      final scanner = MockScanner(
        ems700Replies()..['1800FF00'] = '8EF1015804013380523400A1237FD016FF3E',
      );
      await tester.pumpWidget(MaterialApp(home: Dashboard(transport: scanner)));
      await tester.pumpAndSettle();
      expect(find.text('Proton / EMS700 ECU'), findsOneWidget);
      await connectScanner(tester);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.text('997.0 rpm'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('EMS700 sensors (49)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('EMS700 sensors (49)'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byTooltip('Read Engine temperature'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byTooltip('Read Engine temperature'));
      await tester.pumpAndSettle();
      expect(scanner.commands, contains('2210AA'));
      expect(find.textContaining('40.000'), findsOneWidget);
      await tester.ensureVisible(find.text('EMS700 sensors (49)'));
      await tester.tap(find.text('EMS700 sensors (49)'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Retrieve DTCs'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Retrieve DTCs'));
      await tester.pumpAndSettle();
      expect(find.text('B2123\nC1234\nP0133\nU1016'), findsOneWidget);
      expect(scanner.commands, isNot(contains('03')));
      expect(scanner.commands, isNot(contains('04')));
      await closeDashboard(tester);
    },
  );
  testWidgets('removed Proton profile falls back to Universal', (tester) async {
    configureView(tester);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          ProtocolSelectionStore.channel,
          (call) async => call.method == 'read'
              ? 'proton-a4290f7bb1b8415d92dbb322aea2df53'
              : null,
        );
    final scanner = MockScanner(initialization());
    await tester.pumpWidget(MaterialApp(home: Dashboard(transport: scanner)));
    await tester.pumpAndSettle();
    expect(find.text('Proton / OBD-II / EOBD'), findsOneWidget);
    await tester.tap(find.text('Scan / list'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == 'Connect',
            ),
          )
          .onPressed,
      isNotNull,
    );
    expect(scanner.commands, isEmpty);
    await closeDashboard(tester);
  });

  testWidgets('unknown saved ID defaults to Proton Universal', (tester) async {
    configureView(tester);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          ProtocolSelectionStore.channel,
          (_) async => 'obsolete-id',
        );
    final scanner = MockScanner(initialization());
    await tester.pumpWidget(MaterialApp(home: Dashboard(transport: scanner)));
    await tester.pumpAndSettle();
    expect(find.text('Proton / OBD-II / EOBD'), findsOneWidget);
    await closeDashboard(tester);
  });
  testWidgets('main profile page applies Universal and locks while connected', (
    tester,
  ) async {
    configureView(tester);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          ProtocolSelectionStore.channel,
          (call) async => call.method == 'read'
              ? 'proton-0db477896ae648f0a39b4a73c4488847'
              : null,
        );
    final scanner = MockScanner(initialization());
    await tester.pumpWidget(MaterialApp(home: Dashboard(transport: scanner)));
    await tester.pumpAndSettle();
    expect(find.text('Proton / EMS700 ECU'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('obd-protocol-selector')));
    await tester.pumpAndSettle();
    expect(find.text('Proton'), findsOneWidget);
    expect(find.text('Toyota'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('OBD-II / EOBD'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(scanner.commands, isEmpty);
    expect(find.text('Proton / OBD-II / EOBD'), findsOneWidget);
    await connectScanner(tester);
    expect(scanner.commands, containsAllInOrder(['ATTP0', '0100']));
    expect(find.textContaining('ECU communication: Verified'), findsOneWidget);
    final selector = tester.widget<ListTile>(
      find.byKey(const ValueKey('obd-protocol-selector')),
    );
    expect(selector.onTap, isNull);
    await closeDashboard(tester);
    expect(scanner.connected, isFalse);
  });

  testWidgets(
    'dashboard connects and labels verification as historical after disconnect',
    (tester) async {
      configureView(tester);
      final scanner = MockScanner(initialization());
      await tester.pumpWidget(MaterialApp(home: Dashboard(transport: scanner)));
      expect(
        find.textContaining('ELM327 communication: Not verified'),
        findsOneWidget,
      );
      await connectScanner(tester);
      expect(
        find.textContaining('ELM327 communication: Verified'),
        findsOneWidget,
      );
      expect(
        find.textContaining('ECU communication: Verified'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.text('1726.0 rpm'), findsOneWidget);
      await tester.tap(find.text('Disconnect'));
      await flushConnectionCleanup(tester);
      await tester.pumpAndSettle();
      expect(find.text('Bluetooth: Disconnected'), findsOneWidget);
      expect(
        find.textContaining('Last attempt — ELM327 communication: Verified'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Last attempt — ECU communication: Verified'),
        findsOneWidget,
      );
      await closeDashboard(tester);
      expect(scanner.connected, isFalse);
    },
  );

  testWidgets(
    'terminal failure shows precise stage and permits explicit bounded diagnostics',
    (tester) async {
      configureView(tester);
      final scanner = MockScanner(
        initialization(can: false)..['ATDPN'] = '5\r',
        queuedResponses: {
          '0100': [
            'SEARCHING...\rUNABLE TO CONNECT\r',
            'UNABLE TO CONNECT\r',
            'BUS INIT: ...OK\r41 00 00 10 00 01\r',
          ],
        },
      );
      await tester.pumpWidget(MaterialApp(home: Dashboard(transport: scanner)));
      await connectScanner(tester);
      expect(find.text('Bluetooth: Connected (RFCOMM SPP)'), findsOneWidget);
      expect(
        find.textContaining('ELM327 communication: Verified'),
        findsOneWidget,
      );
      expect(
        find.textContaining('ECU communication: Not verified'),
        findsOneWidget,
      );
      expect(find.text('Failed stage: ECU discovery'), findsOneWidget);
      expect(find.text('Command: 0100'), findsOneWidget);
      expect(
        find.textContaining('Connection profile: Generic'),
        findsNWidgets(2),
      );
      await tester.tap(find.text('Run ECU diagnostics'));
      await flushConnectionCleanup(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.text('KWP fast-init trial: generic Mode 01 verified.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('ECU communication: Verified'),
        findsOneWidget,
      );
      expect(
        scanner.commands.where((command) => command == 'ATTP5'),
        hasLength(1),
      );
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.scrollUntilVisible(
        find.text('Copy diagnostic transcript'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Copy diagnostic transcript'));
      await tester.pump();
      expect(copied, contains('TX ATTP5'));
      expect(copied, contains('RX BUS INIT: ...OK\n41 00'));
      await closeDashboard(tester);
    },
  );

  testWidgets(
    'cancel diagnostic probe closes the socket and leaves last ELM evidence',
    (tester) async {
      configureView(tester);
      final scanner = MockScanner(
        initialization(),
        queuedResponses: {
          '0100': ['UNABLE TO CONNECT\r', null],
        },
      );
      await tester.pumpWidget(MaterialApp(home: Dashboard(transport: scanner)));
      await connectScanner(tester);
      await tester.tap(find.text('Run ECU diagnostics'));
      await flushConnectionCleanup(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Cancel diagnostics'), findsOneWidget);
      expect(
        scanner.commands.where((command) => command == '0100'),
        hasLength(2),
      );
      await tester.tap(find.text('Cancel diagnostics'));
      await flushConnectionCleanup(tester);
      await tester.pumpAndSettle();
      expect(find.text('Bluetooth: Disconnected'), findsOneWidget);
      expect(
        find.textContaining('Last attempt — ELM327 communication: Verified'),
        findsOneWidget,
      );
      expect(scanner.connected, isFalse);
      expect(scanner.commands, isNot(contains('ATTP5')));
      await closeDashboard(tester);
    },
  );

  testWidgets(
    'unknown fuel support and DTC limitation preserve displayed RPM',
    (tester) async {
      configureView(tester);
      final scanner = MockScanner(
        initialization()
          ..['0120'] = 'NO DATA\r'
          ..['ATAL'] = '?\r',
      );
      await tester.pumpWidget(MaterialApp(home: Dashboard(transport: scanner)));
      await connectScanner(tester);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.text('1726.0 rpm'), findsOneWidget);
      expect(find.text('PID support unknown'), findsOneWidget);
      expect(find.textContaining('Fuel capability unknown:'), findsOneWidget);
      expect(find.textContaining('DTC reading unavailable:'), findsOneWidget);
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Retrieve DTCs'),
      );
      expect(button.onPressed, isNull);
      expect(
        find.textContaining('ECU communication: Verified'),
        findsOneWidget,
      );
      await closeDashboard(tester);
    },
  );
}
