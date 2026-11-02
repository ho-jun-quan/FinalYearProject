import 'package:carcare_mobileapp/models/obd_vehicle_profile.dart';
import 'package:carcare_mobileapp/obd/elm_channel.dart';
import 'package:carcare_mobileapp/obd/obd_failure.dart';
import 'package:carcare_mobileapp/obd/obd_session.dart';
import 'package:carcare_mobileapp/services/obd/ems700_protocol.dart';
import 'package:carcare_mobileapp/services/obd/proton_ems700_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mock_scanner.dart';

// Independent golden sequence from the shipped EMS700 profile.
const ems700GoldenInit = [
  'ATZ',
  'ATE0',
  'ATH1',
  'ATS0',
  'ATSP5',
  'ATIB10',
  'ATSH8101F1',
  'ATWM8101F13E',
  'ATSW32',
  'ATSRF1',
  'ATAT1',
  'ATST32',
  'ATFI',
  '81',
  '1081',
  '1800FF00',
  '1802FF00',
  '2210AD',
];

String framedEms700(String command, List<int> data) {
  final body = [
    0x62,
    int.parse(command.substring(2, 4), radix: 16),
    int.parse(command.substring(4, 6), radix: 16),
    ...data,
  ];
  final bytes = [0x80 | body.length, 0xf1, 0x01, ...body];
  bytes.add(bytes.fold<int>(0, (sum, byte) => sum + byte) & 0xff);
  return bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
}

Map<String, String> ems700Replies() => {
  for (final command in ems700GoldenInit) command: 'OK\r',
  for (final definition in ems700Sensors)
    definition.request: framedEms700(definition.request, [100, 3]),
  'ATZ': 'ELM327 v1.5\r',
  '2210AD': '85F1016210ADE80381\r',
  'ATDPN': '5\r',
  'ATRV': '12.4V\r',
  'ATDP': 'ISO 14230-4 KWP (fast init, 10.4 kbaud)\r',
};

Future<void> waitForCommand(
  MockScanner scanner,
  String command,
  int count,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 1));
  while (scanner.commands.where((value) => value == command).length < count &&
      DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  expect(
    scanner.commands.where((value) => value == command).length,
    greaterThanOrEqualTo(count),
  );
}

void main() {
  late MockScanner scanner;
  late ElmChannel channel;
  late ProtonEms700Session session;

  setUp(() {
    scanner = MockScanner(ems700Replies(), chunked: true);
    channel = ElmChannel(
      scanner,
      allowedCommands: OBDProfileConfig.protonEms700CarScanner.allowedCommands,
    );
    session = ProtonEms700Session(
      channel,
      keepAliveInterval: const Duration(hours: 1),
    );
  });
  tearDown(() async {
    await session.dispose();
    await channel.dispose();
    await scanner.dispose();
  });

  test(
    'applies the exact source init then verifies EMS700 and reads metadata',
    () async {
      await session.initialize();
      expect(scanner.commands, [...ems700GoldenInit, 'ATDPN', 'ATRV', 'ATDP']);
      expect(session.elmVerified, isTrue);
      expect(session.ecuVerified, isTrue);
      expect(session.ecuEvidenceObserved, isTrue);
      expect(session.vehicleProtocol, '5');
      expect(session.rpmSupport, PidSupport.supported);
      expect(session.fuelSupport, PidSupport.unsupported);
      expect(session.sensorReadings[12990003]?.value, 997);
      expect(session.adapterVoltage, '12.4V');
      expect(session.protocolDescription, contains('KWP'));
      expect((await session.readRpm()).value, 997);
      final coolant = await session.readSensor(12990000);
      expect(coolant.value, 40);
      expect(coolant.unit, isEmpty); // The source explicitly declares UN0=None.
      expect(scanner.commands, isNot(contains('0100')));
      expect(scanner.commands, isNot(contains('ATTP0')));
      expect(scanner.commands, isNot(contains('ATTP5')));
      expect(scanner.commands, isNot(contains('3E00')));
    },
  );

  test(
    'reads all 47 valid definitions and exposes both malformed source formulas',
    () async {
      await session.initialize();
      final invalid = <String>[];
      for (final definition in ems700Sensors) {
        final reading = await session.readSensor(definition.id);
        if (reading.failure != null) {
          expect(reading.value, isNull);
          expect(reading.failure?.reason, ObdFailureReason.malformedResponse);
          invalid.add(definition.request);
        } else {
          expect(reading.value?.isFinite, isTrue, reason: definition.request);
          expect(reading.unit, definition.unit);
        }
      }
      expect(invalid, ['221169', '22116A']);
      expect(
        scanner.commands.where((command) => command.startsWith('22')).toSet(),
        ems700Sensors.map((sensor) => sensor.request).toSet(),
      );
    },
  );

  test('fuel is undefined and Mode 18 retrieves codes without generic or clearing requests', () async {
    await session.initialize();
    expect((await session.readFuel()).unsupported, isTrue);
    expect(session.dtcAvailable, isTrue);
    scanner.responses['1800FF00'] = '8EF1015804013380523400A1237FD016FF3E';
    expect(await session.retrieveDtcs(), ['B2123', 'C1234', 'P0133', 'U1016']);
    expect(scanner.commands.last, '1800FF00');
    final before = scanner.commands.length;
    for (final command in [
      '04',
      '14',
      '14FFFFFF',
      '03',
      '0100',
      '010C',
      '012F',
      '3E00',
      '221234',
      'ATSH8111F1',
    ]) {
      await expectLater(
        channel.command(command),
        throwsA(
          isA<ObdFailure>().having(
            (failure) => failure.reason,
            'reason',
            ObdFailureReason.commandRejected,
          ),
        ),
      );
    }
    expect(scanner.commands.length, before);
    expect(channel.valid, isTrue);
  });

  test(
    'reset during optional metadata invalidates the verified initialization',
    () async {
      scanner.responses['ATRV'] = 'ELM327 v1.5\r';
      await expectLater(session.initialize(), throwsA(isA<ObdFailure>()));
      expect(channel.valid, isFalse);
      expect(session.ecuVerified, isFalse);
      expect(session.ecuEvidenceObserved, isTrue);
      expect(scanner.commands, isNot(contains('ATDP')));
      final before = scanner.commands.length;
      expect((await session.readRpm()).value, isNull);
      expect(scanner.commands.length, before);
    },
  );

  test(
    'Mode 18 uses one bounded fallback after a complete rejection',
    () async {
      await session.initialize();
      scanner.responses['1800FF00'] = '83F1017F18121E';
      scanner.responses['1802FF00'] = '82F1015800CC';
      final before = scanner.commands.length;
      expect(await session.retrieveDtcs(), isEmpty);
      expect(scanner.commands.skip(before), ['1800FF00', '1802FF00']);
      expect(session.dtcLimitation, contains('1802FF00'));
      expect(session.ecuVerified, isTrue);
    },
  );

  test(
    'complete warmup rejections and optional AT failures defer to final proof',
    () async {
      final notes = <String>[];
      session = ProtonEms700Session(
        channel,
        keepAliveInterval: const Duration(hours: 1),
        log: notes.add,
      );
      scanner.responses.addAll({
        'ATFI': 'NO DATA',
        '81': '7F8112',
        '1081': '7F1012',
        '1800FF00': 'NO DATA',
        '1802FF00': '7F1812',
        'ATWM8101F13E': '?',
        'ATSW32': '?',
        'ATSRF1': '?',
        'ATAT1': '?',
        'ATST32': '?',
      });
      await session.initialize();
      expect(session.ecuVerified, isTrue);
      expect(session.sensorReadings[12990003]?.value, 997);
      expect(
        notes.where((note) => note.contains('compatibility note')),
        hasLength(5),
      );
      expect(scanner.commands, [...ems700GoldenInit, 'ATDPN', 'ATRV', 'ATDP']);
    },
  );

  test(
    'rejected required physical header stops before any ECU request',
    () async {
      scanner.responses['ATSH8101F1'] = '?';
      await expectLater(
        session.initialize(),
        throwsA(
          isA<ObdFailure>()
              .having(
                (failure) => failure.reason,
                'reason',
                ObdFailureReason.commandRejected,
              )
              .having((failure) => failure.command, 'command', 'ATSH8101F1'),
        ),
      );
      expect(scanner.commands, ems700GoldenInit.take(7).toList());
      expect(session.ecuVerified, isFalse);
      expect(session.ecuEvidenceObserved, isFalse);
    },
  );

  for (final example in {
    'wrong DID': '85F1016210AEE80382',
    'negative reply': '83F1017F22128C',
    'bad checksum': '85F1016210ADE80380',
    'identity without ECU data': 'ELM327 v1.5',
  }.entries) {
    test(
      'final proof rejects ${example.key} without a generic fallback',
      () async {
        scanner.responses['2210AD'] = example.value;
        await expectLater(
          session.initialize(),
          throwsA(
            isA<ObdFailure>()
                .having((failure) => failure.command, 'command', '2210AD')
                .having(
                  (failure) => failure.stage,
                  'stage',
                  ObdStage.ecuDiscovery,
                ),
          ),
        );
        expect(session.ecuVerified, isFalse);
        expect(session.ecuEvidenceObserved, isFalse);
        expect(scanner.commands, ems700GoldenInit);
      },
    );
  }

  test(
    'reported protocol mismatch cannot report a connected EMS700 session',
    () async {
      scanner.responses['ATDPN'] = 'A6';
      await expectLater(
        session.initialize(),
        throwsA(
          isA<ObdFailure>()
              .having(
                (failure) => failure.reason,
                'reason',
                ObdFailureReason.protocolUnsupported,
              )
              .having((failure) => failure.command, 'command', 'ATDPN'),
        ),
      );
      expect(session.ecuVerified, isFalse);
      expect(
        session.ecuEvidenceObserved,
        isTrue,
      ); // Historical positive DID was seen.
      expect(scanner.commands.last, 'ATDPN');
    },
  );

  test('keepalive queues behind sensor reads and stops on disposal', () async {
    session = ProtonEms700Session(
      channel,
      keepAliveInterval: const Duration(milliseconds: 10),
    );
    await session.initialize();
    scanner.responses.remove('2210AA');
    final coolant = session.readSensor(12990000);
    await waitForCommand(scanner, '2210AA', 1);
    final rpm = session.readRpm();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      scanner.commands.where((command) => command == '2210AD'),
      hasLength(1),
      reason: 'Neither queued live RPM nor keepalive may overtake the coolant response.',
    );
    scanner.respond(framedEms700('2210AA', [100]));
    expect((await coolant).value, 40);
    expect((await rpm).value, 997);
    await waitForCommand(scanner, '2210AD', 3);
    expect(scanner.commands, isNot(contains('3E00')));
    await session.dispose();
    final count = scanner.commands.length;
    await Future<void>.delayed(const Duration(milliseconds: 35));
    expect(scanner.commands.length, count);
    expect(channel.valid, isFalse);
  });

  test(
    'a sensor timeout poisons the channel and ignores later successful bytes',
    () async {
      await channel.dispose();
      channel = ElmChannel(
        scanner,
        timeout: const Duration(milliseconds: 15),
        allowedCommands:
            OBDProfileConfig.protonEms700CarScanner.allowedCommands,
      );
      final failures = <Object>[];
      session = ProtonEms700Session(
        channel,
        keepAliveInterval: const Duration(hours: 1),
        onFailure: failures.add,
      );
      await session.initialize();
      scanner.responses.remove('2210AD');
      final failed = await session.readRpm();
      expect(failed.value, isNull);
      expect(failed.failure?.reason, ObdFailureReason.commandTimeout);
      expect(session.ecuVerified, isFalse);
      expect(channel.valid, isFalse);
      scanner.respond('85F1016210ADE80381');
      await Future<void>.delayed(Duration.zero);
      final count = scanner.commands.length;
      expect((await session.readRpm()).value, isNull);
      expect(scanner.commands.length, count);
      expect(failures, isNotEmpty);
    },
  );

  test(
    'cancellation prevents a queued sensor read from using old response bytes',
    () async {
      await session.initialize();
      scanner.responses.remove('2210AA');
      final pending = session.readSensor(12990000);
      await waitForCommand(scanner, '2210AA', 1);
      final queued = session.readRpm();
      session.cancel();
      scanner.respond(framedEms700('2210AA', [100]));
      expect((await pending).value, isNull);
      expect((await queued).value, isNull);
      expect(channel.valid, isFalse);
      expect(session.ecuVerified, isFalse);
      expect(session.sensorReadings.containsKey(12990000), isFalse);
      expect(
        scanner.commands.where((command) => command == '2210AD'),
        hasLength(1),
      );
    },
  );

  test('adapter reset requires a fresh session before any later data can verify ECU', () async {
    await session.initialize();
    scanner.responses['2210AD'] = 'ELM327 v1.5\r';
    expect((await session.readRpm()).value, isNull);
    expect(session.ecuVerified, isFalse);
    expect(channel.valid, isFalse);
    scanner.responses['2210AD'] = '85F1016210ADE80381';
    scanner.respond('85F1016210ADE80381');
    final count = scanner.commands.length;
    expect((await session.readRpm()).value, isNull);
    expect(scanner.commands.length, count);
    expect(session.ecuVerified, isFalse);
  });

  test('new initialization clears old evidence and must establish a fresh final proof', () async {
    await session.initialize();
    expect(session.sensorReadings[12990003]?.value, 997);
    scanner.responses['2210AD'] = '83F1017F22128C';
    await expectLater(session.initialize(), throwsA(isA<ObdFailure>()));
    expect(session.ecuVerified, isFalse);
    expect(session.ecuEvidenceObserved, isFalse);
    expect(session.sensorReadings, isEmpty);
  });
}
