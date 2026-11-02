import 'dart:async';

import 'package:carcare_mobileapp/bluetooth/transport.dart';
import 'package:carcare_mobileapp/models/obd_vehicle_profile.dart';
import 'package:carcare_mobileapp/models/vehicle_protocol_catalog.dart';
import 'package:carcare_mobileapp/obd/elm_channel.dart';
import 'package:carcare_mobileapp/obd/obd_failure.dart';
import 'package:carcare_mobileapp/obd/obd_parser.dart';
import 'package:carcare_mobileapp/services/obd/kwp2000_ecu_service.dart';
import 'package:carcare_mobileapp/services/obd/legacy_obd_parser.dart';
import 'package:carcare_mobileapp/ui/debug_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mock_scanner.dart';

// Literal wire fixtures, including independently specified physical KWP headers
// and checksums. They are not generated from the production profile or parser.
Map<String, String> _toyotaResponses({String protocol = '4'}) => {
  'ATZ': 'ELM327 v1.5\r',
  'ATD': 'OK\r',
  'ATE0': 'OK\r',
  'ATL0': 'OK\r',
  'ATH1': 'OK\r',
  'ATI': 'ELM327 v1.5\r',
  'ATS1': 'OK\r',
  'ATM0': 'OK\r',
  'ATSP4': 'OK\r',
  'ATAT1': 'OK\r',
  '0100': 'BUS INIT: OK\r86 F1 10 41 00 00 10 00 01 D9\r',
  'ATDPN': '$protocol\r',
  'ATAL': 'OK\r',
  '0120': '86 F1 10 41 20 00 02 00 00 EA\r',
  'ATRV': '12.4V\r',
  'ATDP': 'ISO 14230-4 KWP (5 BAUD INIT)\r',
  '010C': '84 F1 10 41 0C 1A F8 E4\r',
  '012F': '83 F1 18 41 2F 80 7C\r',
  '03': '87 F1 10 43 01 33 00 00 00 00 FF\r',
};

const _initializationWire = [
  'ATZ',
  'ATD',
  'ATE0',
  'ATL0',
  'ATH1',
  'ATI',
  'ATS1',
  'ATM0',
  'ATSP4',
  'ATAT1',
  '0100',
  'ATDPN',
  'ATAL',
  '0120',
  'ATRV',
  'ATDP',
];

void _expectOnlyToyotaProtocol(List<String> commands) {
  const forbidden = {
    'ATTP0',
    'ATTP5',
    'ATSP0',
    'ATSP3',
    'ATSP5',
    'ATFI',
    'ATSI',
    '3E00',
    '04',
  };
  expect(commands.where(forbidden.contains), isEmpty);
  expect(commands.where((command) => command.startsWith('ATSH')), isEmpty);
  expect(commands.where((command) => command.startsWith('ATIB')), isEmpty);
}

class _Fixture {
  _Fixture({
    Map<String, String>? responses,
    Map<String, Duration> responseDelays = const {},
  }) : scanner = MockScanner(
         responses ?? _toyotaResponses(),
         responseDelays: responseDelays,
       ) {
    channel = ElmChannel(
      scanner,
      timeout: const Duration(seconds: 8),
      allowedCommands: OBDProfileConfig.toyotaKwp5Baud.allowedCommands,
    );
    service = KWP2000ECUService.fromChannel(
      channel,
      config: OBDProfileConfig.toyotaKwp5Baud,
    );
  }

  final MockScanner scanner;
  late final ElmChannel channel;
  late final KWP2000ECUService service;

  Future<void> dispose() async {
    await service.dispose();
    await channel.dispose();
    await scanner.dispose();
  }
}

class _TrackingScanner extends MockScanner {
  _TrackingScanner(super.responses);

  int connectCalls = 0;
  final didDispose = Completer<void>();

  @override
  Future<void> connect(ScannerDevice device) async {
    connectCalls++;
    await super.connect(device);
  }

  @override
  Future<void> dispose() async {
    await super.dispose();
    if (!didDispose.isCompleted) didDispose.complete();
  }
}

String _normalize(String response) => LegacyObdParser.normalize(
  response,
  config: OBDProfileConfig.toyotaKwp5Baud,
  command: '010C',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Toyota five-baud preset keeps factory headers and its own protocol',
    () {
      const config = OBDProfileConfig.toyotaKwp5Baud;
      expect(config.profile, VehicleProfile.toyotaKwp5Baud);
      expect(config.protocol, 4);
      expect(config.header, isNull);
      expect(config.discoveryTimeout, const Duration(seconds: 15));
      expect(config.usesTesterPresent, isFalse);
      expect(config.setupCommands, ['ATSP4', 'ATAT1']);
      expect(config.allowedCommands, contains('ATD'));
      expect(OBDProfileConfig.forProfile(config.profile), same(config));
      _expectOnlyToyotaProtocol(config.allowedCommands.toList());
      expect(OBDProfileConfig.toyotaCorolla2005.protocol, 3);
      expect(OBDProfileConfig.toyotaCorolla2005.header, '686AF1');
      expect(OBDProfileConfig.protonCamproEms700.protocol, 5);
      expect(OBDProfileConfig.protonCamproEms700.header, '8111F1');
    },
  );

  for (final protocol in ['4', 'A4']) {
    test(
      'five-baud initialization has exact wire order and verifies $protocol',
      () async {
        final fixture = _Fixture(
          responses: _toyotaResponses(protocol: protocol),
        );
        addTearDown(fixture.dispose);

        await fixture.service.connectAndInitialize();

        expect(fixture.scanner.commands, _initializationWire);
        expect(fixture.service.state, ECUConnectionState.connected);
        expect(fixture.service.elmVerified, isTrue);
        expect(fixture.service.ecuVerified, isTrue);
        expect(fixture.service.vehicleProtocol, protocol);
        expect(fixture.service.rpmSupported, isTrue);
        expect(fixture.service.fuelSupported, isTrue);
        _expectOnlyToyotaProtocol(fixture.scanner.commands);
      },
    );
  }

  for (final protocol in ['3', 'A3', '5', 'A5']) {
    test(
      'five-baud selection rejects protocol $protocol without falling back',
      () async {
        final fixture = _Fixture(
          responses: _toyotaResponses(protocol: protocol),
        );
        addTearDown(fixture.dispose);

        await expectLater(
          fixture.service.connectAndInitialize(),
          throwsA(
            isA<ObdFailure>()
                .having((failure) => failure.command, 'command', 'ATDPN')
                .having(
                  (failure) => failure.reason,
                  'reason',
                  ObdFailureReason.protocolUnsupported,
                ),
          ),
        );

        expect(fixture.service.state, ECUConnectionState.error);
        expect(fixture.service.ecuVerified, isFalse);
        expect(
          fixture.scanner.commands.where((command) => command == '0100'),
          hasLength(1),
        );
        _expectOnlyToyotaProtocol(fixture.scanner.commands);
      },
    );
  }

  test(
    'Toyota KWP accepts multiple ECU sources and separate payload lengths',
    () {
      final payload = _normalize(
        '84 F1 10 41 0C 00 00 D2\r80 F1 18 04 41 0C 1A F8 EC\r',
      );
      expect(ObdParser.pid(payload, 0x0c, 2), [
        [0, 0],
        [0x1a, 0xf8],
      ]);
      expect(_normalize('84F110410C1AF8E4'), '41 0C 1A F8');
      expect(
        () => LegacyObdParser.normalize(
          '84 F1 18 41 0C 1A F8 EC',
          config: OBDProfileConfig.protonCamproEms700,
          command: '010C',
        ),
        throwsA(isA<ObdFailure>()),
      );
    },
  );

  for (final response in [
    '41 0C 1A F8', // Header-free data.
    '48 6B 10 41 0C 1A F8 22', // ISO 9141 envelope.
    'C4 F1 10 41 0C 1A F8 24', // Functional KWP address mode.
    '84 33 10 41 0C 1A F8 26', // Not addressed to the tester.
    '84 F1 F1 41 0C 1A F8 C5', // Tester cannot be an ECU source.
    '85 F1 10 41 0C 1A F8 E5', // Inline length exceeds payload.
    '80 F1 10 00 41 0C 1A F8 E0', // Zero separate payload length.
    '84 F1 10 41 0C 1A F8 E5', // Incorrect checksum.
    '84 F1 10 41 0C 1A F8', // Truncated checksum.
  ]) {
    test('Toyota KWP rejects malformed envelope $response', () {
      expect(() => _normalize(response), throwsA(isA<ObdFailure>()));
    });
  }

  test('five-baud RPM, fuel and Mode 03 decode only the KWP payload', () async {
    final fixture = _Fixture();
    addTearDown(fixture.dispose);
    await fixture.service.connectAndInitialize();

    expect((await fixture.service.readRpm()).value, 1726);
    expect((await fixture.service.readFuel()).value, closeTo(50.196, 0.001));
    expect(await fixture.service.retrieveDtcs(), ['P0133']);
    expect(fixture.scanner.commands.skip(_initializationWire.length), [
      '010C',
      '012F',
      '03',
    ]);
    _expectOnlyToyotaProtocol(fixture.scanner.commands);
  });

  testWidgets(
    'five-baud first probe can exceed the ordinary eight-second budget',
    (tester) async {
      final fixture = _Fixture(
        responseDelays: {'0100': const Duration(seconds: 9)},
      );
      var completed = false;
      final initialization = fixture.service.connectAndInitialize().then((_) {
        completed = true;
      });
      await tester.pump();
      expect(fixture.scanner.commands.last, '0100');
      await tester.pump(const Duration(seconds: 8));
      expect(completed, isFalse);
      expect(fixture.channel.valid, isTrue);
      expect(fixture.service.state, ECUConnectionState.initializing);
      await tester.pump(const Duration(seconds: 1));
      await initialization;
      expect(completed, isTrue);
      expect(fixture.service.ecuVerified, isTrue);
      expect(fixture.scanner.commands, _initializationWire);

      fixture.service.startKeepAliveLoop();
      await tester.pump(const Duration(seconds: 10));
      expect(fixture.scanner.commands, _initializationWire);
      await tester.runAsync(fixture.dispose);
    },
  );

  testWidgets('cancelled five-baud probe ignores a late ECU reply', (
    tester,
  ) async {
    final fixture = _Fixture(
      responseDelays: {'0100': const Duration(seconds: 9)},
    );
    final expectation = expectLater(
      fixture.service.connectAndInitialize(),
      throwsA(
        isA<ObdFailure>().having(
          (failure) => failure.reason,
          'reason',
          ObdFailureReason.cancelled,
        ),
      ),
    );
    await tester.pump();
    expect(fixture.scanner.commands.last, '0100');
    await tester.pump(const Duration(seconds: 2));
    fixture.service.cancel();
    await tester.pump();
    await expectation;
    final commands = List<String>.of(fixture.scanner.commands);
    await tester.pump(const Duration(seconds: 10));

    expect(fixture.service.state, ECUConnectionState.disconnected);
    expect(fixture.service.ecuVerified, isFalse);
    expect(fixture.channel.valid, isFalse);
    expect(fixture.scanner.commands, commands);
    expect(fixture.scanner.commands, isNot(contains('ATDPN')));
    _expectOnlyToyotaProtocol(fixture.scanner.commands);
    await tester.runAsync(fixture.dispose);
  });

  test(
    'Toyota selector reconnects from Proton with factory protocol defaults',
    () async {
      final scanner = _TrackingScanner({
        ..._toyotaResponses(),
        'ATSP5': 'OK\r',
        'ATSH8111F1': 'OK\r',
        'ATIB10': 'OK\r',
        'ATDPN': '5\r',
        '0100': '86 F1 11 41 00 00 10 00 01 DA\r',
        '0120': '86 F1 11 41 20 00 02 00 00 EB\r',
      })..connected = false;
      final controller = DebugController(scanner);
      addTearDown(() async {
        await controller.disconnect();
        controller.dispose();
        await scanner.didDispose.future;
      });
      const device = ScannerDevice('mock', 'ELM', paired: true);
      await controller.selectProfile(OBDProfileConfig.protonCamproEms700);
      await controller.connect(device);
      expect(controller.ready, isTrue);
      expect(scanner.commands, contains('ATSH8111F1'));
      await controller.disconnect();
      scanner.responses
        ..clear()
        ..addAll(_toyotaResponses());
      final previousCount = scanner.commands.length;

      await controller.selectProtocolOption(
        VehicleProtocolCatalog.toyotaKwp5Baud,
      );

      expect(
        controller.selectedProtocolOption,
        same(VehicleProtocolCatalog.toyotaKwp5Baud),
      );
      expect(controller.selectedProfile.profile, VehicleProfile.toyotaKwp5Baud);
      expect(controller.attemptProfile?.profile, VehicleProfile.toyotaKwp5Baud);
      expect(controller.ready, isTrue);
      expect(controller.protocol, '4');
      expect(controller.kwpTrialAttempted, isFalse);
      expect(scanner.connectCalls, 2);
      final toyotaCommands = scanner.commands.skip(previousCount).toList();
      expect(toyotaCommands, _initializationWire);
      _expectOnlyToyotaProtocol(toyotaCommands);
    },
  );
}
