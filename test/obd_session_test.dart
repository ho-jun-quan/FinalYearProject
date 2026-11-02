import 'package:flutter_test/flutter_test.dart';
import 'package:carcare_mobileapp/bluetooth/transport.dart';
import 'package:carcare_mobileapp/obd/elm_channel.dart';
import 'package:carcare_mobileapp/obd/obd_failure.dart';
import 'package:carcare_mobileapp/obd/obd_session.dart';

import 'mock_scanner.dart';

void main() {
  late MockScanner scanner;
  late ElmChannel channel;
  setUp(() {
    scanner = MockScanner(initialization(), chunked: true);
    channel = ElmChannel(scanner);
  });
  tearDown(() async {
    await channel.dispose();
    await scanner.dispose();
  });

  test(
    'initialize verifies ELM and ECU, then reads sequentially including DTCs',
    () async {
      final session = ObdSession(channel);
      await session.initialize();
      expect(session.elmVerified && session.ecuVerified, isTrue);
      expect(session.can, isTrue);
      expect((await session.readRpm()).value, 1726);
      expect((await session.readFuel()).value, closeTo(50.196, .001));
      expect(await session.retrieveDtcs(), ['P0133']);
      expect(scanner.commands.sublist(scanner.commands.length - 3), [
        '010C',
        '012F',
        '03',
      ]);
      expect(scanner.commands, isNot(contains('04')));
    },
  );
  test('unsupported bitmap avoids PID requests', () async {
    scanner.responses['0100'] = '41 00 00 00 00 00';
    final session = ObdSession(channel);
    await session.initialize();
    expect((await session.readRpm()).unsupported, isTrue);
    expect((await session.readFuel()).unsupported, isTrue);
    expect(scanner.commands, isNot(contains('010C')));
    expect(scanner.commands, isNot(contains('0120')));
    expect(scanner.commands, isNot(contains('012F')));
  });
  test('ELM identity alone does not verify ECU', () async {
    scanner.responses['0100'] = 'SEARCHING...\rUNABLE TO CONNECT\r';
    final session = ObdSession(channel);
    await expectLater(
      session.initialize(),
      throwsA(
        isA<ObdFailure>()
            .having(
              (e) => e.reason,
              'reason',
              ObdFailureReason.ecuDiscoveryFailed,
            )
            .having((e) => e.stage, 'stage', ObdStage.ecuDiscovery)
            .having((e) => e.command, 'command', '0100')
            .having((e) => e.elapsed, 'elapsed', isNotNull)
            .having(
              (e) => e.rawResponse,
              'raw response',
              scanner.responses['0100'],
            ),
      ),
    );
    expect(session.elmVerified, isTrue);
    expect(session.ecuVerified, isFalse);
    expect(session.ecuEvidenceObserved, isFalse);
    expect(channel.valid, isTrue);
    expect(session.adapterVoltage, '12.4V');
    expect(session.protocolDescription, isNotEmpty);
  });
  test('wrong interface rejected before polling', () async {
    scanner.responses['ATI'] = 'Proprietary VCI';
    await expectLater(
      ObdSession(channel).initialize(),
      throwsA(isA<DebugFailure>()),
    );
    expect(scanner.commands, isNot(contains('0100')));
  });
  test(
    'legacy ECU can reject CAN formatting without losing live PIDs',
    () async {
      scanner.responses.addAll(initialization(can: false));
      scanner.responses['ATCAF1'] = '?';
      final session = ObdSession(channel);
      await session.initialize();
      expect((await session.readRpm()).value, 1726);
      expect(await session.retrieveDtcs(), ['P0133']);
    },
  );
  test(
    'rejected long-message support disables DTCs and preserves live data',
    () async {
      scanner.responses['ATAL'] = '?';
      final session = ObdSession(channel);
      await session.initialize();
      expect(session.ecuVerified, isTrue);
      expect(session.dtcAvailable, isFalse);
      expect(session.dtcLimitation, contains('ATAL'));
      expect((await session.readRpm()).value, 1726);
      await expectLater(
        session.retrieveDtcs(),
        throwsA(
          isA<ObdFailure>().having(
            (e) => e.reason,
            'reason',
            ObdFailureReason.protocolUnsupported,
          ),
        ),
      );
      expect(scanner.commands, isNot(contains('03')));
    },
  );
  test('CAN rejects unavailable autoformatting before live data', () async {
    scanner.responses['ATCAF1'] = '?';
    await expectLater(
      ObdSession(channel).initialize(),
      throwsA(
        isA<ObdFailure>()
            .having(
              (e) => e.reason,
              'reason',
              ObdFailureReason.protocolUnsupported,
            )
            .having((e) => e.command, 'command', 'ATCAF1'),
      ),
    );
    expect(scanner.commands, isNot(contains('010C')));
  });
  test(
    'read failures replace values and invalidate ECU communication status',
    () async {
      final session = ObdSession(channel);
      await session.initialize();
      scanner.responses['012F'] = 'NO DATA';
      final reading = await session.readFuel();
      expect(reading.value, isNull);
      expect(reading.unsupported, isFalse);
      expect(reading.error, contains('NO DATA'));
      expect(reading.failure?.reason, ObdFailureReason.noData);
      expect(reading.failure?.stage, ObdStage.liveData);
      expect(reading.failure?.command, '012F');
      expect(reading.failure?.rawResponse, 'NO DATA');
      expect(reading.failure?.elapsed, isNotNull);
      expect(session.ecuVerified, isFalse);
      expect(session.ecuEvidenceObserved, isTrue);
    },
  );
  test(
    'temporary protocol setup requires memory-off and no persistent fallback',
    () async {
      final session = ObdSession(channel);
      await session.initializeAdapter();
      expect(scanner.commands, contains('ATM0'));
      expect(scanner.commands, isNot(contains('0100')));
      await session.discoverEcu();
      expect(
        scanner.commands.indexOf('ATM0'),
        lessThan(scanner.commands.indexOf('ATTP0')),
      );
      expect(scanner.commands, isNot(contains('ATSP0')));
      expect(scanner.commands, isNot(contains('ATTP5')));
    },
  );
  test('unsupported temporary controls fail rather than saving persistent settings', () async {
    for (final command in ['ATM0', 'ATTP0']) {
      scanner.responses[command] = '?';
      final session = ObdSession(channel);
      await expectLater(
        session.initialize(),
        throwsA(
          isA<ObdFailure>()
              .having((e) => e.command, 'command', command)
              .having(
                (e) => e.reason,
                'reason',
                ObdFailureReason.commandRejected,
              ),
        ),
      );
      expect(session.elmVerified, isTrue);
      expect(session.ecuVerified, isFalse);
      expect(scanner.commands, isNot(contains('ATSP0')));
      scanner.responses[command] = 'OK\r';
    }
  });
  test('selected KWP trial closes prior protocol and accepts only matching ECU data', () async {
    final session = ObdSession(channel);
    await session.initializeAdapter();
    scanner.responses['ATDPN'] = '5\r';
    scanner.responses['0100'] = 'BUS INIT: ...\rOK\r41 00 00 10 00 01\r';
    await session.discoverEcu(protocol: 5);
    expect(session.ecuVerified, isTrue);
    expect(session.can, isFalse);
    expect(session.vehicleProtocol, '5');
    expect(
      scanner.commands.where((c) => ['ATPC', 'ATTP5', '0100'].contains(c)),
      ['ATPC', 'ATTP5', '0100'],
    );
    expect(scanner.commands, isNot(contains('ATTP0')));
  });
  test('selected KWP trial rejects a reported protocol mismatch', () async {
    final session = ObdSession(channel);
    await session.initializeAdapter();
    await expectLater(
      session.discoverEcu(protocol: 5),
      throwsA(
        isA<ObdFailure>()
            .having(
              (e) => e.reason,
              'reason',
              ObdFailureReason.protocolUnsupported,
            )
            .having((e) => e.command, 'command', 'ATDPN'),
      ),
    );
    expect(
      session.ecuVerified,
      isTrue,
      reason:
          'valid matching 41 00 was seen, even though profile metadata failed',
    );
    expect(session.rpmSupport, PidSupport.unknown);
    expect(session.dtcAvailable, isFalse);
  });
  test(
    'failed optional fuel discovery retains RPM and reports unknown support',
    () async {
      for (final response in [
        'NO DATA',
        '?',
        '41 20 GG 02 00 00',
        '7F 01 12',
      ]) {
        scanner.responses['0120'] = response;
        final session = ObdSession(channel);
        await session.initialize();
        expect(session.ecuVerified, isTrue, reason: response);
        expect(session.rpmSupport, PidSupport.supported);
        expect(session.fuelSupport, PidSupport.unknown);
        expect(session.fuelSupportError?.command, '0120');
        final reading = await session.readFuel();
        expect(reading.value, isNull);
        expect(reading.unsupported, isFalse);
        expect(reading.supportUnknown, isTrue);
        expect(reading.failure, same(session.fuelSupportError));
        expect(reading.error, isNotEmpty);
        expect((await session.readRpm()).value, 1726);
        expect(scanner.commands, isNot(contains('012F')));
      }
    },
  );
  test('a negative fuel bitmap is the supported unsupported state', () async {
    scanner.responses['0120'] = '41 20 00 00 00 00';
    final session = ObdSession(channel);
    await session.initialize();
    expect(session.fuelSupport, PidSupport.unsupported);
    expect(session.fuelSupportError, isNull);
    expect((await session.readFuel()).unsupported, isTrue);
    expect((await session.readFuel()).supportUnknown, isFalse);
    expect(scanner.commands, isNot(contains('012F')));
  });
  test('optional support timeout invalidates channel rather than claiming partial connection', () async {
    await channel.dispose();
    channel = ElmChannel(scanner, timeout: const Duration(milliseconds: 10));
    scanner.responses.remove('0120');
    final session = ObdSession(channel);
    await expectLater(
      session.initialize(),
      throwsA(
        isA<ObdFailure>()
            .having((e) => e.reason, 'reason', ObdFailureReason.commandTimeout)
            .having((e) => e.command, 'command', '0120'),
      ),
    );
    expect(channel.valid, isFalse);
    expect(session.ecuVerified, isFalse);
    expect(session.elmVerified, isTrue);
    expect(session.fuelSupport, PidSupport.unknown);
    expect(scanner.commands, isNot(contains('ATRV')));
  });
  test(
    'optional metadata rejection is a limitation and not a discovery failure',
    () async {
      scanner.responses['ATRV'] = '?';
      scanner.responses['ATDP'] = '?';
      final session = ObdSession(channel);
      await session.initialize();
      expect(session.ecuVerified, isTrue);
      expect(channel.valid, isTrue);
      expect(session.metadataErrors.keys, containsAll(['ATRV', 'ATDP']));
      expect(session.adapterVoltage, isNull);
      expect(session.protocolDescription, isNull);
    },
  );
  test(
    'optional metadata timeout poisons a previously successful channel',
    () async {
      await channel.dispose();
      channel = ElmChannel(scanner, timeout: const Duration(milliseconds: 10));
      scanner.responses.remove('ATRV');
      final session = ObdSession(channel);
      await expectLater(
        session.initialize(),
        throwsA(
          isA<ObdFailure>()
              .having(
                (e) => e.reason,
                'reason',
                ObdFailureReason.commandTimeout,
              )
              .having((e) => e.command, 'command', 'ATRV'),
        ),
      );
      expect(
        session.metadataErrors['ATRV']?.reason,
        ObdFailureReason.commandTimeout,
      );
      expect(channel.valid, isFalse);
      expect(session.ecuVerified, isFalse);
      expect(session.ecuEvidenceObserved, isTrue);
      expect(scanner.commands, isNot(contains('ATDP')));
    },
  );
  test(
    'metadata timeout preserves the original complete discovery failure',
    () async {
      await channel.dispose();
      channel = ElmChannel(scanner, timeout: const Duration(milliseconds: 10));
      scanner.responses['0100'] = 'SEARCHING...\rUNABLE TO CONNECT\r';
      scanner.responses.remove('ATRV');
      final session = ObdSession(channel);
      await expectLater(
        session.initialize(),
        throwsA(
          isA<ObdFailure>()
              .having(
                (e) => e.reason,
                'reason',
                ObdFailureReason.ecuDiscoveryFailed,
              )
              .having((e) => e.command, 'command', '0100'),
        ),
      );
      expect(channel.valid, isFalse);
      expect(session.elmVerified, isTrue);
      expect(session.ecuVerified, isFalse);
      expect(
        session.metadataErrors['ATRV']?.reason,
        ObdFailureReason.commandTimeout,
      );
    },
  );
  test('discovery has a separate budget from ordinary commands', () async {
    await channel.dispose();
    await scanner.dispose();
    scanner = MockScanner(
      initialization(),
      responseDelays: {'0100': const Duration(milliseconds: 30)},
    );
    channel = ElmChannel(scanner, timeout: const Duration(milliseconds: 10));
    final session = ObdSession(channel);
    await session.initializeAdapter();
    await session.discoverEcu();
    expect(session.ecuVerified, isTrue);
    expect(channel.valid, isTrue);
    expect(channel.lastRecord?.command, '0120');
  });
  test('concurrent requests are serialized through complete prompts', () async {
    final results = await Future.wait([
      channel.command('010C'),
      channel.command('012F'),
    ]);
    expect(scanner.commands, ['010C', '012F']);
    expect(results[0], contains('41 0C'));
    expect(results[1], contains('41 2F'));
  });
  test('Mode 04 is refused before transport write', () async {
    await expectLater(channel.command('04'), throwsA(isA<DebugFailure>()));
    expect(scanner.commands, isEmpty);
  });
  test(
    'timeout invalidates queued requests and ignores late response',
    () async {
      await channel.dispose();
      channel = ElmChannel(scanner, timeout: const Duration(milliseconds: 10));
      scanner.responses.remove('010C');
      final first = channel.command('010C');
      final next = channel.command('012F');
      await expectLater(first, throwsA(isA<DebugFailure>()));
      await expectLater(next, throwsA(isA<DebugFailure>()));
      expect(scanner.commands, ['010C']);
      expect(channel.valid, isFalse);
    },
  );
  test('connection loss fails pending command', () async {
    scanner.responses.remove('010C');
    final response = channel.command('010C');
    await Future<void>.delayed(Duration.zero);
    scanner.drop();
    await expectLater(response, throwsA(isA<DebugFailure>()));
    expect(channel.valid, isFalse);
  });
  test('stalled writes time out without an unhandled response error', () async {
    await channel.dispose();
    await scanner.dispose();
    scanner = MockScanner(initialization(), stallWrites: true);
    channel = ElmChannel(scanner, timeout: const Duration(milliseconds: 10));
    await expectLater(channel.command('010C'), throwsA(isA<DebugFailure>()));
    expect(channel.valid, isFalse);
  });
  test('delayed reply cannot satisfy a queued command after timeout', () async {
    await channel.dispose();
    await scanner.dispose();
    scanner = MockScanner(
      initialization(),
      delay: const Duration(milliseconds: 40),
    );
    channel = ElmChannel(scanner, timeout: const Duration(milliseconds: 10));
    final first = channel.command('010C');
    final second = channel.command('012F');
    await Future.wait([
      expectLater(first, throwsA(isA<DebugFailure>())),
      expectLater(second, throwsA(isA<DebugFailure>())),
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(scanner.commands, ['010C']);
    expect(channel.valid, isFalse);
  });
}
