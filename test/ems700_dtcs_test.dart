import 'package:carcare_mobileapp/obd/obd_failure.dart';
import 'package:carcare_mobileapp/services/obd/ems700_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

String mode18Frame(List<int> body) {
  final bytes = [0x80 | body.length, 0xf1, 0x01, ...body];
  bytes.add(bytes.fold<int>(0, (sum, byte) => sum + byte) & 0xff);
  return bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
}

void main() {
  test(
    'Mode 18 decodes count/code/status triplets into all four SAE families',
    () {
      const response = '8EF1015804013380523400A1237FD016FF3E';
      expect(Ems700Protocol.dtcs(response, command: '1800FF00'), [
        'B2123',
        'C1234',
        'P0133',
        'U1016',
      ]);
      expect(
        Ems700Protocol.dtcs(
          '1802FF00\rBUS INIT: ...OK\r8E F1 01 58 04 01 33 80 52 34 00 A1 23 7F D0 16 FF 3E\r>',
          command: '1802FF00',
        ),
        ['B2123', 'C1234', 'P0133', 'U1016'],
      );
      expect(Ems700Protocol.payload(response, command: '1800FF00'), [
        4,
        1,
        0x33,
        0x80,
        0x52,
        0x34,
        0,
        0xa1,
        0x23,
        0x7f,
        0xd0,
        0x16,
        0xff,
      ]);
    },
  );

  test('zero count is valid only with no extra data', () {
    expect(Ems700Protocol.dtcs('82F1015800CC', command: '1800FF00'), isEmpty);
    expect(Ems700Protocol.dtcs('82F1015800CC', command: '1802FF00'), isEmpty);
    expect(
      () => Ems700Protocol.dtcs(
        mode18Frame([0x58, 0, 1, 0x33, 0x80]),
        command: '1800FF00',
      ),
      throwsA(isA<ObdFailure>()),
    );
  });

  test(
    'status bytes do not become codes; zero pairs and duplicates are omitted',
    () {
      final response = mode18Frame([
        0x58,
        4,
        1,
        0x33,
        0xff,
        0,
        0,
        0xd0,
        1,
        0x33,
        0,
        0xd0,
        0x16,
        0x52,
      ]);
      expect(Ems700Protocol.dtcs(response, command: '1800FF00'), [
        'P0133',
        'U1016',
      ]);
    },
  );

  test(
    'DTC count requires exactly complete two-byte code plus status triplets',
    () {
      for (final body in <List<int>>[
        [0x58], // Missing count.
        [0x58, 1],
        [0x58, 1, 1, 0x33], // Missing status.
        [0x58, 2, 1, 0x33, 0x80], // One of two entries absent.
        [0x58, 1, 1, 0x33, 0x80, 0], // Trailing data beyond count.
        [0x58, 0xff, 1, 0x33, 0x80],
      ]) {
        final response = mode18Frame(body);
        expect(
          () => Ems700Protocol.dtcs(response, command: '1800FF00'),
          throwsA(
            isA<ObdFailure>()
                .having(
                  (failure) => failure.reason,
                  'reason',
                  ObdFailureReason.malformedResponse,
                )
                .having((failure) => failure.command, 'command', '1800FF00')
                .having((failure) => failure.rawResponse, 'response', response),
          ),
          reason: body.toString(),
        );
      }
    },
  );

  test('negative, wrong-service, wrong-address and checksum failures are not empty DTCs', () {
    expect(
      () => Ems700Protocol.dtcs('83F1017F18121E', command: '1800FF00'),
      throwsA(
        isA<ObdFailure>().having(
          (failure) => failure.reason,
          'reason',
          ObdFailureReason.ecuRejected,
        ),
      ),
    );
    for (final response in [
      mode18Frame([0x59, 0]),
      mode18Frame([0x43, 0]),
      '82F1015800CD', // Corrupt checksum.
      '8201F15800CC', // Request addresses instead of response addresses.
      '5800', // Header-free response is not accepted in this profile.
      '1800FF00\r>',
      'NO DATA',
    ]) {
      expect(
        () => Ems700Protocol.dtcs(response, command: '1800FF00'),
        throwsA(isA<ObdFailure>()),
        reason: response,
      );
    }
  });

  test('only the two recovered Mode 18 read requests enter the DTC parser', () {
    for (final command in [
      '04',
      '14',
      '14FFFFFF',
      '03',
      '1802FFFF',
      '18FF00',
    ]) {
      expect(
        () => Ems700Protocol.dtcs('82F1015800CC', command: command),
        throwsArgumentError,
        reason: command,
      );
    }
  });
}
