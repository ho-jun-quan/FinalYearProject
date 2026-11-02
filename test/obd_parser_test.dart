import 'package:flutter_test/flutter_test.dart';
import 'package:carcare_mobileapp/bluetooth/transport.dart';
import 'package:carcare_mobileapp/obd/obd_parser.dart';
import 'package:carcare_mobileapp/obd/obd_failure.dart';

void main() {
  test('RPM accepts echo, search status, whitespace and compact bytes', () {
    expect(ObdParser.rpm('010C\rSEARCHING...\r41 0C 1A F8\r>'), 1726);
    expect(ObdParser.rpm('410C0000'), 0);
    expect(ObdParser.rpm('410CFFFF'), 16383.75);
  });
  test('fuel percent boundary values', () {
    expect(ObdParser.fuel('41 2F 00'), 0);
    expect(ObdParser.fuel('41 2F FF'), 100);
    expect(ObdParser.fuel('41 2F 80'), closeTo(50.196, .001));
  });
  test('legacy bus-init success is status, including split OK lines', () {
    for (final status in [
      'BUS INIT: ...OK\r',
      'BUS INIT: ...\rOK\r',
      'BUS INIT:\r...OK\r',
      'SEARCHING...BUS INIT: ...OK\r',
      'SEARCHING...\rBUS INIT: OK\r',
      'BUS INIT: ...OK ',
    ]) {
      expect(ObdParser.rpm('${status}41 0C 1A F8\r>'), 1726, reason: status);
    }
    expect(ObdParser.dtcs('BUS INIT: ...OK\r43 01 33', can: false), ['P0133']);
  });
  test(
    'bus-init failure is distinct from an error following successful init',
    () {
      for (final response in [
        'BUS INIT: ...ERROR\r>',
        'BUS INIT: ...\rERROR\r>',
        'BUS INIT:\r...ERROR\r>',
        'SEARCHING...BUS INIT: ...ERROR\r>',
      ]) {
        expect(
          () => ObdParser.rpm(response),
          throwsA(
            isA<ObdFailure>()
                .having(
                  (e) => e.reason,
                  'reason',
                  ObdFailureReason.busInitializationFailed,
                )
                .having((e) => e.command, 'command', '010C')
                .having((e) => e.rawResponse, 'raw response', response),
          ),
        );
      }
      const response = 'BUS INIT: ...OK\rDATA ERROR\r>';
      expect(
        () => ObdParser.rpm(response),
        throwsA(
          isA<ObdFailure>()
              .having((e) => e.reason, 'reason', ObdFailureReason.ecuRejected)
              .having((e) => e.rawResponse, 'raw response', response),
        ),
      );
    },
  );
  test('status without matching OBD payload never establishes ECU proof', () {
    for (final response in ['OK', 'BUS INIT: ...OK', 'BUS INIT: ...', 'A5']) {
      expect(
        () => ObdParser.pid(response, 0, 4),
        throwsA(
          isA<ObdFailure>().having(
            (e) => e.reason,
            'reason',
            ObdFailureReason.malformedResponse,
          ),
        ),
        reason: response,
      );
    }
  });
  test(
    'terminal discovery and no-data preserve raw evidence and classification',
    () {
      for (final entry in {
        'SEARCHING...\rUNABLE TO CONNECT\r':
            ObdFailureReason.ecuDiscoveryFailed,
        'NO DATA\r': ObdFailureReason.noData,
        '41 00 GG 10 00 01': ObdFailureReason.malformedResponse,
        '7F 01 12': ObdFailureReason.ecuRejected,
      }.entries) {
        expect(
          () => ObdParser.pid(entry.key, 0, 4),
          throwsA(
            isA<ObdFailure>()
                .having((e) => e.reason, 'reason', entry.value)
                .having((e) => e.command, 'command', '0100')
                .having((e) => e.rawResponse, 'raw response', entry.key),
          ),
        );
      }
    },
  );
  test('bitmap support across multiple ECU replies', () {
    expect(ObdParser.supported('41 00 00 10 00 01', 0, 0x0c), isTrue);
    expect(
      ObdParser.supported('41 00 00 00 00 00\r41 00 00 10 00 01', 0, 0x0c),
      isTrue,
    );
    expect(ObdParser.supported('41 20 00 02 00 00', 0x20, 0x2f), isTrue);
    expect(ObdParser.supported('41 20 00 00 00 00', 0x20, 0x2f), isFalse);
  });
  test('legacy DTC pairs decode all four families and skip zero padding', () {
    expect(
      ObdParser.dtcs('03\r43 01 33 52 34 A1 23\r43 D0 16 00 00', can: false),
      ['B2123', 'C1234', 'P0133', 'U1016'],
    );
  });
  test('CAN count byte, multiple ECUs and deduplication', () {
    expect(ObdParser.dtcs('43 02 01 33 D0 16\r43 01 01 33', can: true), [
      'P0133',
      'U1016',
    ]);
    expect(ObdParser.dtcs('43 00', can: true), isEmpty);
    expect(ObdParser.dtcs('43 00 00 00 00 00 00', can: false), isEmpty);
  });
  test('ELM CAN multiline assembly honors length and sequence', () {
    expect(
      ObdParser.dtcs('00A\r0: 43 04 01 33 52 34\r1: A1 23 D0 16', can: true),
      ['B2123', 'C1234', 'P0133', 'U1016'],
    );
    expect(
      () => ObdParser.dtcs(
        '00A\r0: 43 04 01 33 52 34\r2: A1 23 D0 16',
        can: true,
      ),
      throwsA(isA<DebugFailure>()),
    );
    expect(
      () => ObdParser.dtcs('00A\r0: 43 04 01 33', can: true),
      throwsA(isA<DebugFailure>()),
    );
  });
  test('NO DATA is an error, never an unsupported PID or No DTCs', () {
    expect(() => ObdParser.fuel('NO DATA'), throwsA(isA<DebugFailure>()));
    expect(
      () => ObdParser.dtcs('NO DATA', can: true),
      throwsA(isA<DebugFailure>()),
    );
  });
  test(
    'wrong PID, truncated data, headers, garbage and negative response reject',
    () {
      for (final response in [
        '41 0D 01',
        '41 0C 01',
        '7E8 04 41 0C 1A F8',
        '41 0C GG 00',
        '7F 01 12',
        'UNABLE TO CONNECT',
        'CAN ERROR',
        '?',
      ]) {
        expect(
          () => ObdParser.rpm(response),
          throwsA(isA<DebugFailure>()),
          reason: response,
        );
      }
      for (final response in [
        '44 00',
        '43 02 01 33',
        '43 01 01',
        '43 00 01 33',
      ]) {
        expect(
          () => ObdParser.dtcs(response, can: true),
          throwsA(isA<DebugFailure>()),
          reason: response,
        );
      }
    },
  );
}
