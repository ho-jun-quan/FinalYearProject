import 'dart:async';
import 'dart:convert';

import 'package:carcare_mobileapp/models/obd_vehicle_profile.dart';
import 'package:carcare_mobileapp/obd/elm_channel.dart';
import 'package:carcare_mobileapp/obd/obd_failure.dart';
import 'package:carcare_mobileapp/services/obd/kwp2000_ecu_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mock_scanner.dart';

String legacyFrame(List<int> payload, {bool toyota = false}) {
  final bytes = toyota
      ? <int>[0x48, 0x6b, 0x10, ...payload]
      : <int>[0x80 | payload.length, 0xf1, 0x11, ...payload];
  bytes.add(bytes.fold<int>(0, (sum, byte) => sum + byte) & 0xff);
  return '${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(' ')}\r';
}

Map<String, String> legacyResponses({bool toyota = false}) => {
  ...initialization(can: false),
  for (final command in [
    'ATH1',
    'ATSP5',
    'ATSP3',
    'ATSH8111F1',
    'ATSH686AF1',
    'ATIB10',
  ])
    command: 'OK\r',
  '0100': legacyFrame([0x41, 0x00, 0x00, 0x10, 0x00, 0x01], toyota: toyota),
  '0120': legacyFrame([0x41, 0x20, 0x00, 0x02, 0x00, 0x00], toyota: toyota),
  '010C': legacyFrame([0x41, 0x0c, 0x1a, 0xf8], toyota: toyota),
  '012F': legacyFrame([0x41, 0x2f, 0x80], toyota: toyota),
  '03': legacyFrame([0x43, 0x01, 0x33, 0x00, 0x00], toyota: toyota),
  '3E00': legacyFrame([0x7e, 0x00]),
  'ATDPN': toyota ? '3\r' : '5\r',
};

class CallbackSink implements Sink<List<int>> {
  CallbackSink(this.onAdd);
  final void Function(List<int>) onAdd;
  bool closed = false;

  @override
  void add(List<int> data) {
    if (closed) throw StateError('Sink closed');
    onAdd(data);
  }

  @override
  void close() => closed = true;
}

void main() {
  late MockScanner scanner;
  late ElmChannel channel;
  late KWP2000ECUService service;

  void fixture({
    OBDProfileConfig config = OBDProfileConfig.protonCamproEms700,
    Map<String, String>? responses,
    void Function(Object)? onFailure,
    Duration timeout = const Duration(seconds: 8),
  }) {
    scanner = MockScanner(responses ?? legacyResponses());
    channel = ElmChannel(
      scanner,
      timeout: timeout,
      allowedCommands: config.allowedCommands,
    );
    service = KWP2000ECUService.fromChannel(
      channel,
      config: config,
      onFailure: onFailure,
    );
  }

  Future<void> closeFixture() async {
    await service.dispose();
    await channel.dispose();
    await scanner.dispose();
  }

  test(
    'EMS700 initialization binds the requested protocol and verifies ECU',
    () async {
      fixture();
      addTearDown(closeFixture);
      expect(service.state, ECUConnectionState.disconnected);
      await service.connectAndInitialize();
      expect(service.state, ECUConnectionState.connected);
      expect(service.elmVerified, isTrue);
      expect(service.ecuVerified, isTrue);
      expect(service.ecuEvidenceObserved, isTrue);
      expect(service.rpmSupported, isTrue);
      expect(service.fuelSupported, isTrue);
      expect(
        scanner.commands,
        containsAllInOrder([
          'ATZ',
          'ATE0',
          'ATL0',
          'ATH1',
          'ATSP5',
          'ATSH8111F1',
          'ATIB10',
          '0100',
        ]),
      );
      expect(scanner.commands, isNot(contains('ATSP0')));
      expect(scanner.commands, isNot(contains('ATTP5')));
      expect(scanner.commands, isNot(contains('04')));
    },
  );

  for (final response in ['NO DATA', 'ERROR', 'UNABLE TO CONNECT', 'OK']) {
    test('handshake rejects $response without declaring ECU success', () async {
      fixture(responses: legacyResponses()..['0100'] = response);
      addTearDown(closeFixture);
      await expectLater(
        service.connectAndInitialize(),
        throwsA(isA<ObdFailure>()),
      );
      expect(service.state, ECUConnectionState.error);
      expect(service.elmVerified, isTrue);
      expect(service.ecuVerified, isFalse);
      expect(service.ecuEvidenceObserved, isFalse);
    });
  }

  test('adapter command rejection stops before the ECU request', () async {
    fixture(responses: legacyResponses()..['ATSH8111F1'] = '?');
    addTearDown(closeFixture);
    await expectLater(
      service.connectAndInitialize(),
      throwsA(
        isA<ObdFailure>().having(
          (failure) => failure.command,
          'command',
          'ATSH8111F1',
        ),
      ),
    );
    expect(scanner.commands, isNot(contains('0100')));
    expect(service.state, ECUConnectionState.error);
  });

  test('wrong PID with a valid frame does not verify the ECU', () async {
    fixture(
      responses: legacyResponses()
        ..['0100'] = legacyFrame([0x41, 0x20, 0x00, 0x02, 0x00, 0x00]),
    );
    addTearDown(closeFixture);
    await expectLater(
      service.connectAndInitialize(),
      throwsA(isA<ObdFailure>()),
    );
    expect(service.ecuVerified, isFalse);
    expect(service.ecuEvidenceObserved, isFalse);
  });

  test(
    'legacy framed RPM, fuel and DTC replies use the payload decoders',
    () async {
      fixture();
      addTearDown(closeFixture);
      await service.connectAndInitialize();
      final rpm = await service.readRpm();
      final fuel = await service.readFuel();
      expect(rpm.value, 1726);
      expect(rpm.unit, 'rpm');
      expect(fuel.value, closeTo(50.196, 0.001));
      expect(await service.retrieveDtcs(), ['P0133']);
    },
  );

  test(
    'raw byte stream accepts fragmented prompts and serializes reads',
    () async {
      final input = StreamController<List<int>>();
      final commands = <String>[];
      final responses = legacyResponses();
      final output = CallbackSink((bytes) {
        final command = ascii.decode(bytes).trim();
        commands.add(command);
        final response = responses[command];
        if (response == null) return;
        for (final byte in ascii.encode('$response>')) {
          input.add([byte]);
        }
      });
      final rawService = KWP2000ECUService(input: input.stream, output: output);
      addTearDown(() async {
        await rawService.dispose();
        await input.close();
      });
      await rawService.connectAndInitialize();
      final readings = await Future.wait([
        rawService.readRpm(),
        rawService.readFuel(),
      ]);
      expect(readings.first.value, 1726);
      expect(readings.last.value, closeTo(50.196, 0.001));
      expect(commands.sublist(commands.length - 2), ['010C', '012F']);
    },
  );

  test('disposing a raw service cancels its pending handshake', () async {
    final input = StreamController<List<int>>();
    final commands = <String>[];
    final responses = legacyResponses()..remove('0100');
    final output = CallbackSink((bytes) {
      final command = ascii.decode(bytes).trim();
      commands.add(command);
      final response = responses[command];
      if (response != null) input.add(ascii.encode('$response>'));
    });
    final rawService = KWP2000ECUService(input: input.stream, output: output);
    final expectation = expectLater(
      rawService.connectAndInitialize(),
      throwsA(
        isA<ObdFailure>().having(
          (failure) => failure.reason,
          'reason',
          ObdFailureReason.cancelled,
        ),
      ),
    );
    for (var attempt = 0; attempt < 200; attempt++) {
      if (commands.isNotEmpty && commands.last == '0100') break;
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(commands.last, '0100');
    await rawService.dispose();
    await expectation;
    final before = commands.length;
    input.add(ascii.encode('${legacyFrame([0x41, 0, 0, 0x10, 0, 1])}>'));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(commands.length, before);
    expect(rawService.state, ECUConnectionState.disconnected);
    expect(rawService.ecuVerified, isFalse);
    expect(output.closed, isFalse);
    await input.close();
  });

  testWidgets('idle tester-present loop is idempotent and stops cleanly', (
    tester,
  ) async {
    fixture();
    await service.connectAndInitialize();
    service.startKeepAliveLoop();
    service.startKeepAliveLoop();
    await tester.pump(const Duration(milliseconds: 2499));
    expect(scanner.commands, isNot(contains('3E00')));
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(
      scanner.commands.where((command) => command == '3E00'),
      hasLength(1),
    );
    service.stopKeepAliveLoop();
    await tester.pump(const Duration(seconds: 10));
    expect(
      scanner.commands.where((command) => command == '3E00'),
      hasLength(1),
    );
    await tester.runAsync(closeFixture);
  });

  testWidgets('recent telemetry suppresses tester-present until idle', (
    tester,
  ) async {
    fixture();
    await service.connectAndInitialize();
    service.startKeepAliveLoop();
    await tester.pump(const Duration(seconds: 2));
    await service.readRpm();
    await tester.pump(const Duration(milliseconds: 500));
    expect(scanner.commands, isNot(contains('3E00')));
    await tester.pump(const Duration(milliseconds: 2500));
    await tester.pump();
    expect(
      scanner.commands.where((command) => command == '3E00'),
      hasLength(1),
    );
    await tester.runAsync(closeFixture);
  });

  testWidgets('pending telemetry prevents overlapping reads and keepalive', (
    tester,
  ) async {
    fixture();
    await service.connectAndInitialize();
    scanner.responses.remove('010C');
    final commandCount = scanner.commands.length;
    final rpm = service.readRpm();
    final fuel = service.readFuel();
    await tester.pump();
    expect(scanner.commands.skip(commandCount), ['010C']);
    await tester.pump(const Duration(milliseconds: 2500));
    expect(scanner.commands.skip(commandCount), ['010C']);
    scanner.respond(legacyFrame([0x41, 0x0c, 0x1a, 0xf8]));
    await tester.pump();
    expect((await rpm).value, 1726);
    expect((await fuel).value, closeTo(50.196, 0.001));
    expect(scanner.commands.skip(commandCount), ['010C', '012F']);
    await tester.runAsync(closeFixture);
  });

  testWidgets(
    'overdue keepalive runs as soon as a delayed telemetry reply ends',
    (tester) async {
      fixture();
      await service.connectAndInitialize();
      scanner.responses.remove('010C');
      final commandCount = scanner.commands.length;
      final rpm = service.readRpm();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2500));
      expect(scanner.commands.skip(commandCount), ['010C']);
      await tester.pump(const Duration(milliseconds: 100));
      scanner.respond(legacyFrame([0x41, 0x0c, 0x1a, 0xf8]));
      await tester.pump();
      expect((await rpm).value, 1726);
      expect(scanner.commands.skip(commandCount), ['010C', '3E00']);
      expect(service.state, ECUConnectionState.connected);
      await tester.runAsync(closeFixture);
    },
  );

  test(
    'completed handshake failure retains metadata and the original failure',
    () async {
      fixture(
        responses: legacyResponses()
          ..['0100'] = 'UNABLE TO CONNECT\r'
          ..['ATDP'] = 'ISO 14230-4 KWP (fast init)\r',
      );
      addTearDown(closeFixture);
      await expectLater(
        service.connectAndInitialize(),
        throwsA(
          isA<ObdFailure>()
              .having((failure) => failure.command, 'command', '0100')
              .having(
                (failure) => failure.reason,
                'reason',
                ObdFailureReason.ecuDiscoveryFailed,
              ),
        ),
      );
      expect(scanner.commands, containsAllInOrder(['0100', 'ATRV', 'ATDP']));
      expect(service.adapterVoltage, '12.4V');
      expect(service.protocolDescription, 'ISO 14230-4 KWP (FAST INIT)');
      expect(service.lastFailure?.command, '0100');
      expect(service.lastFailure?.rawResponse, 'UNABLE TO CONNECT\r');
      expect(channel.valid, isTrue);
      expect(service.state, ECUConnectionState.error);
    },
  );

  testWidgets('metadata timeout preserves a completed handshake failure', (
    tester,
  ) async {
    fixture(
      responses: legacyResponses()
        ..['0100'] = 'UNABLE TO CONNECT\r'
        ..remove('ATRV'),
      timeout: const Duration(seconds: 1),
    );
    final initialization = service.connectAndInitialize();
    final expectation = expectLater(
      initialization,
      throwsA(
        isA<ObdFailure>()
            .having((failure) => failure.command, 'command', '0100')
            .having(
              (failure) => failure.reason,
              'reason',
              ObdFailureReason.ecuDiscoveryFailed,
            ),
      ),
    );
    await tester.pump();
    expect(scanner.commands.last, 'ATRV');
    await tester.pump(const Duration(seconds: 1));
    await expectation;
    expect(service.lastFailure?.command, '0100');
    expect(service.lastFailure?.rawResponse, 'UNABLE TO CONNECT\r');
    expect(
      service.metadataErrors['ATRV']?.reason,
      ObdFailureReason.commandTimeout,
    );
    expect(channel.valid, isFalse);
    expect(service.ecuVerified, isFalse);
    expect(service.state, ECUConnectionState.error);
    expect(scanner.commands, isNot(contains('ATDP')));
    await tester.runAsync(closeFixture);
  });

  testWidgets('failed tester-present ends the session and periodic writes', (
    tester,
  ) async {
    final failures = <Object>[];
    fixture(
      responses: legacyResponses()..['3E00'] = 'NO DATA',
      onFailure: failures.add,
    );
    await service.connectAndInitialize();
    service.startKeepAliveLoop();
    await tester.pump(const Duration(milliseconds: 2500));
    await tester.pump();
    expect(service.state, ECUConnectionState.error);
    expect(service.ecuVerified, isFalse);
    expect(service.ecuEvidenceObserved, isTrue);
    expect(failures, hasLength(1));
    await tester.pump(const Duration(seconds: 10));
    expect(
      scanner.commands.where((command) => command == '3E00'),
      hasLength(1),
    );
    await tester.runAsync(closeFixture);
  });

  test(
    'telemetry timeout poisons the channel and ignores late replies',
    () async {
      fixture(timeout: const Duration(milliseconds: 10));
      addTearDown(closeFixture);
      await service.connectAndInitialize();
      scanner.responses.remove('010C');
      final rpm = await service.readRpm();
      expect(rpm.failure?.reason, ObdFailureReason.commandTimeout);
      expect(channel.valid, isFalse);
      scanner.respond(legacyFrame([0x41, 0x0c, 0x1a, 0xf8]));
      final before = scanner.commands.length;
      await service.readFuel();
      expect(scanner.commands.length, before);
      expect(service.ecuVerified, isFalse);
    },
  );

  testWidgets('Toyota slow-init never sends a KWP tester-present request', (
    tester,
  ) async {
    fixture(
      config: OBDProfileConfig.toyotaCorolla2005,
      responses: legacyResponses(toyota: true),
    );
    await service.connectAndInitialize();
    expect(service.state, ECUConnectionState.connected);
    expect(
      scanner.commands,
      containsAllInOrder(['ATSP3', 'ATSH686AF1', '0100']),
    );
    service.startKeepAliveLoop();
    await tester.pump(const Duration(seconds: 10));
    expect(scanner.commands, isNot(contains('3E00')));
    expect((await service.readRpm()).value, 1726);
    await tester.runAsync(closeFixture);
  });

  test(
    'raw service switches profiles with a reset and fresh header binding',
    () async {
      final input = StreamController<List<int>>();
      final commands = <String>[];
      var responses = legacyResponses();
      final output = CallbackSink((bytes) {
        final command = ascii.decode(bytes).trim();
        commands.add(command);
        final response = responses[command];
        if (response != null) input.add(ascii.encode('$response>'));
      });
      final rawService = KWP2000ECUService(input: input.stream, output: output);
      addTearDown(() async {
        await rawService.dispose();
        await input.close();
      });

      await rawService.connectAndInitialize();
      final beforeToyota = commands.length;
      responses = legacyResponses(toyota: true);
      await rawService.connectAndInitialize(
        config: OBDProfileConfig.toyotaCorolla2005,
      );
      expect(
        commands.skip(beforeToyota),
        containsAllInOrder(['ATZ', 'ATSP3', 'ATSH686AF1', '0100']),
      );
      expect(commands.skip(beforeToyota), isNot(contains('ATSH8111F1')));
      expect((await rawService.readRpm()).value, 1726);

      final beforeGeneric = commands.length;
      responses = initialization();
      await rawService.connectAndInitialize(
        config: OBDProfileConfig.genericAuto,
      );
      expect(
        commands.skip(beforeGeneric),
        containsAllInOrder(['ATZ', 'ATSP0', '0100']),
      );
      expect(
        commands
            .skip(beforeGeneric)
            .where((command) => command.startsWith('ATSH')),
        isEmpty,
      );
      expect((await rawService.readRpm()).value, 1726);
      expect((await rawService.readFuel()).value, closeTo(50.196, 0.001));
      expect(rawService.state, ECUConnectionState.connected);
      expect(rawService.ecuVerified, isTrue);
    },
  );
}
