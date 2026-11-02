import 'package:flutter_test/flutter_test.dart';
import 'package:carcare_mobileapp/obd/connection_profile.dart';
import 'package:carcare_mobileapp/obd/ecu_connection_diagnostics.dart';
import 'package:carcare_mobileapp/obd/elm_channel.dart';
import 'package:carcare_mobileapp/obd/obd_failure.dart';
import 'package:carcare_mobileapp/obd/obd_session.dart';

import 'mock_scanner.dart';

void main() {
  late MockScanner scanner;
  late ElmChannel channel;
  late ObdSession session;
  void createFixture() {
    scanner = MockScanner(
      initialization(),
      queuedResponses: {
        '0100': [
          'SEARCHING...\rUNABLE TO CONNECT\r',
          'BUS INIT: ...OK\r41 00 00 10 00 01\r',
        ],
      },
    );
    channel = ElmChannel(scanner);
    session = ObdSession(channel);
  }

  tearDown(() async {
    await channel.dispose();
    await scanner.dispose();
  });

  test(
    'one automatic failure followed by verified selected generic protocol',
    () async {
      createFixture();
      scanner.responses['ATDPN'] = '5\r';
      final diagnostics = EcuConnectionDiagnostics(channel, session);
      await diagnostics.run();
      expect(diagnostics.attempts.length, 2);
      expect(
        diagnostics.attempts.first.failure?.reason,
        ObdFailureReason.ecuDiscoveryFailed,
      );
      expect(diagnostics.selectedProfile, ConnectionProfile.kwpFastInitTrial);
      expect(session.elmVerified && session.ecuVerified, isTrue);
      expect(scanner.commands.where((s) => s == '0100').length, 2);
      expect(
        scanner.commands,
        containsAllInOrder(['ATM0', 'ATTP0', '0100', 'ATPC', 'ATTP5', '0100']),
      );
      expect(scanner.commands.where((s) => s.startsWith('ATSP')), isEmpty);
      expect(scanner.commands, isNot(contains('04')));
    },
  );

  test(
    'two terminal failures stop without loop and keep responding ELM',
    () async {
      createFixture();
      scanner.queuedResponses['0100'] = [
        'UNABLE TO CONNECT',
        'BUS INIT: ...ERROR',
      ];
      final diagnostics = EcuConnectionDiagnostics(channel, session);
      await expectLater(
        diagnostics.run(),
        throwsA(isA<ObdFailure>().having((e) => e.command, 'command', '0100')),
      );
      expect(diagnostics.attempts.length, 2);
      expect(session.elmVerified, isTrue);
      expect(session.ecuVerified, isFalse);
      expect(channel.valid && scanner.connected, isTrue);
      expect(scanner.commands.where((s) => s == '0100').length, 2);
    },
  );

  test(
    'memory rejection never silently substitutes persistent settings',
    () async {
      createFixture();
      scanner.responses['ATM0'] = '?';
      await expectLater(
        EcuConnectionDiagnostics(channel, session).run(),
        throwsA(isA<ObdFailure>()),
      );
      expect(
        scanner.commands.where(
          (s) => s.startsWith('ATSP') || s.startsWith('ATTP'),
        ),
        isEmpty,
      );
    },
  );

  test('selected protocol acknowledgement alone cannot verify ECU', () async {
    createFixture();
    scanner.queuedResponses['0100'] = ['UNABLE TO CONNECT', 'OK'];
    await expectLater(
      EcuConnectionDiagnostics(channel, session).run(),
      throwsA(isA<ObdFailure>()),
    );
    expect(session.ecuVerified, isFalse);
  });

  testWidgets('host timeout poisons channel and prevents selected trial', (
    tester,
  ) async {
    createFixture();
    scanner.queuedResponses['0100'] = [null];
    final diagnostics = EcuConnectionDiagnostics(
      channel,
      session,
      automaticTimeout: const Duration(seconds: 1),
    );
    final expectation = expectLater(
      diagnostics.run(),
      throwsA(
        isA<ObdFailure>().having(
          (e) => e.reason,
          'reason',
          ObdFailureReason.commandTimeout,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await expectation;
    expect(channel.valid, isFalse);
    expect(scanner.commands, isNot(contains('ATTP5')));
  });

  testWidgets('overall deadline cancels in-flight probe and any later trials', (
    tester,
  ) async {
    createFixture();
    scanner.queuedResponses['0100'] = [null];
    final diagnostics = EcuConnectionDiagnostics(
      channel,
      session,
      overallBudget: const Duration(seconds: 1),
    );
    final expectation = expectLater(
      diagnostics.run(),
      throwsA(
        isA<ObdFailure>().having(
          (e) => e.reason,
          'reason',
          ObdFailureReason.budgetExceeded,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await expectation;
    scanner.respond('41 00 00 10 00 01');
    await tester.pump();
    expect(channel.valid, isFalse);
    expect(session.ecuVerified, isFalse);
    expect(scanner.commands, isNot(contains('ATTP5')));
  });

  testWidgets('metadata timeout does not duplicate successful discovery', (
    tester,
  ) async {
    createFixture();
    scanner.queuedResponses['0100'] = ['41 00 00 10 00 01'];
    scanner.responses.remove('ATRV');
    final diagnostics = EcuConnectionDiagnostics(channel, session);
    final expectation = expectLater(
      diagnostics.run(),
      throwsA(isA<ObdFailure>().having((e) => e.command, 'command', 'ATRV')),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 8));
    await expectation;
    expect(diagnostics.attempts, hasLength(1));
    expect(diagnostics.attempts.single.succeeded, isTrue);
    expect(diagnostics.selectedProfile, ConnectionProfile.genericAutomatic);
    expect(session.ecuEvidenceObserved, isTrue);
    expect(session.ecuVerified, isFalse);
    expect(channel.valid, isFalse);
    expect(scanner.commands, isNot(contains('ATTP5')));
  });

  testWidgets(
    'metadata timeout preserves both failed probes as primary result',
    (tester) async {
      createFixture();
      scanner.queuedResponses['0100'] = [
        'UNABLE TO CONNECT',
        'UNABLE TO CONNECT',
      ];
      scanner.responses.remove('ATRV');
      final diagnostics = EcuConnectionDiagnostics(channel, session);
      final expectation = expectLater(
        diagnostics.run(),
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
      await tester.pump();
      await tester.pump(const Duration(seconds: 8));
      await expectation;
      expect(diagnostics.attempts, hasLength(2));
      expect(
        session.metadataErrors['ATRV']?.reason,
        ObdFailureReason.commandTimeout,
      );
      expect(channel.valid, isFalse);
    },
  );
}
