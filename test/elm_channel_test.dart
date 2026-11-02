import 'package:flutter_test/flutter_test.dart';
import 'package:carcare_mobileapp/obd/command_record.dart';
import 'package:carcare_mobileapp/obd/elm_channel.dart';
import 'package:carcare_mobileapp/obd/obd_failure.dart';

import 'mock_scanner.dart';

void main() {
  testWidgets('discovery can complete after ordinary eight-second budget', (
    tester,
  ) async {
    final scanner = MockScanner(
      initialization(),
      responseDelays: {'0100': const Duration(seconds: 9)},
    );
    final records = <CommandRecord>[];
    final channel = ElmChannel(scanner, onRecord: records.add);
    final reply = channel.command(
      '0100',
      timeout: const Duration(seconds: 30),
      stage: ObdStage.ecuDiscovery,
    );
    final expectation = expectLater(reply, completion(contains('41 00')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 9));
    await expectation;
    expect(channel.valid, isTrue);
    expect(records.single.stage, ObdStage.ecuDiscovery);
    await tester.runAsync(() async {
      await channel.dispose();
      await scanner.dispose();
    });
  });

  testWidgets(
    'timeout retains partial reply and late prompt cannot satisfy queue',
    (tester) async {
      final scanner = MockScanner(initialization()..remove('0100'));
      final records = <CommandRecord>[];
      final channel = ElmChannel(scanner, onRecord: records.add);
      final first = channel.command('0100', stage: ObdStage.ecuDiscovery);
      final second = channel.command('012F');
      final firstExpectation = expectLater(
        first,
        throwsA(
          isA<ObdFailure>()
              .having(
                (e) => e.reason,
                'reason',
                ObdFailureReason.commandTimeout,
              )
              .having((e) => e.rawResponse, 'raw', 'SEARCHING...\r'),
        ),
      );
      final secondExpectation = expectLater(second, throwsA(isA<ObdFailure>()));
      await tester.pump();
      scanner.respond('SEARCHING...\r', prompt: false);
      await tester.pump();
      await tester.pump(const Duration(seconds: 8));
      await firstExpectation;
      await secondExpectation;
      scanner.respond('41 00 00 10 00 01\r');
      await tester.pump();
      expect(scanner.commands, ['0100']);
      expect(records.single.failure?.reason, ObdFailureReason.commandTimeout);
      expect(records.single.rawResponse, 'SEARCHING...\r');
      expect(channel.valid, isFalse);
      await tester.runAsync(() async {
        await channel.dispose();
        await scanner.dispose();
      });
    },
  );

  test('full record contains untruncated response and parsing context', () async {
    final response =
        '41 00 00 10 00 01\r${List.filled(20, '41 00 00 10 00 01').join('\r')}';
    final scanner = MockScanner({'0100': response}, chunked: true);
    final channel = ElmChannel(scanner);
    expect(
      await channel.command('0100', stage: ObdStage.ecuDiscovery),
      response,
    );
    expect(
      channel.lastRecord!.format(),
      contains(response.replaceAll('\r', '\n')),
    );
    final contextual = channel.contextualize(
      const ObdFailure(
        'bad payload',
        reason: ObdFailureReason.malformedResponse,
      ),
      '0100',
      ObdStage.ecuDiscovery,
    );
    expect(contextual.rawResponse, response);
    expect(contextual.command, '0100');
    expect(contextual.elapsed, isNotNull);
    await channel.dispose();
    await scanner.dispose();
  });

  test('only documented trial controls are added to the allowlist', () async {
    final scanner = MockScanner(initialization());
    final channel = ElmChannel(scanner);
    for (final command in [
      '04',
      'ATSH8110F1',
      'ATKW0',
      'ATBI',
      'ATSP5',
      '21',
      '3E',
    ]) {
      await expectLater(
        channel.command(command),
        throwsA(
          isA<ObdFailure>().having(
            (e) => e.reason,
            'reason',
            ObdFailureReason.commandRejected,
          ),
        ),
      );
    }
    expect(scanner.commands, isEmpty);
    await channel.dispose();
    await scanner.dispose();
  });
}
