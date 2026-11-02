import 'package:carcare_mobileapp/obd/obd_failure.dart';
import 'package:carcare_mobileapp/services/obd/ems700_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

String kwp(List<int> body, {int target = 0xf1, int source = 0x01}) {
  final bytes = [0x80 | body.length, target, source, ...body];
  bytes.add(bytes.fold<int>(0, (sum, byte) => sum + byte) & 0xff);
  return bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
}

Ems700Sensor sensor(String request) =>
    ems700Sensors.firstWhere((sensor) => sensor.request == request);

void main() {
  final malformed = isA<ObdFailure>().having(
    (failure) => failure.reason,
    'reason',
    ObdFailureReason.malformedResponse,
  );

  test('RPM uses the source B*255+A formula over post-DID data', () {
    expect(Ems700Protocol.rpm('85F1016210ADE80381'), 997);
    expect(
      Ems700Protocol.rpm(
        '2210AD\rBUS INIT: ...OK\r85 F1 01 62 10 AD E8 03 81\r>',
      ),
      997,
    );
    expect(Ems700Protocol.rpm(kwp([0x62, 0x10, 0xad, 0xff, 0xff])), 65280);
    expect(Ems700Protocol.rpm(kwp([0x62, 0x10, 0xad, 0, 0])), 0);
    expect(sensor('2210AD').byteLength, 1);
    expect(sensor('2210AD').decode([1, 2]), 511);
  });

  test('KWP parser accepts a separate length byte and identical replies', () {
    expect(Ems700Protocol.rpm('80F101056210ADE80381'), 997);
    expect(Ems700Protocol.rpm('85F1016210ADE80381\r85F1016210ADE80381'), 997);
    expect(
      Ems700Protocol.payload(
        '85F1016210ADE80381',
        command: '22 10 AD',
        minimumDataLength: 2,
      ),
      [0xe8, 3],
    );
  });

  test(
    'address, framing, checksum, DID, payload length and echo are validated',
    () {
      final invalid = [
        kwp([0x62, 0x10, 0xad, 1, 2], target: 0x01),
        kwp([0x62, 0x10, 0xad, 1, 2], source: 0x11),
        'C5F1016210ADE803C1', // Functional frame with a consistent checksum.
        '85F1016210ADE80380', // Corrupted checksum.
        '86F1016210ADE80382', // Declared byte length is longer than the frame.
        '80F101066210ADE80382', // Separate length is also validated.
        kwp([0x62, 0x10, 0xae, 1, 2]),
        kwp([0x61, 0x10, 0xad, 1, 2]),
        kwp([0x62, 0x10, 0xad]),
        kwp([0x62, 0x10, 0xad, 1]),
        '85F1016210ADE803', // Missing checksum.
        '6210ADE803', // Headers must remain on.
        '2210AD\r>',
        'OK\r>',
        '85F1016210ADGG0381',
      ];
      for (final response in invalid) {
        expect(
          () => Ems700Protocol.rpm(response),
          throwsA(malformed),
          reason: response,
        );
      }
    },
  );

  test('ECU negative replies retain the command, reason and raw evidence', () {
    const response = '83F1017F221228';
    expect(
      () => Ems700Protocol.rpm(response),
      throwsA(
        isA<ObdFailure>()
            .having(
              (failure) => failure.reason,
              'reason',
              ObdFailureReason.ecuRejected,
            )
            .having((failure) => failure.command, 'command', '2210AD')
            .having((failure) => failure.rawResponse, 'raw response', response),
      ),
    );
    expect(() => Ems700Protocol.rpm('NO DATA'), throwsA(isA<ObdFailure>()));
    expect(
      () => Ems700Protocol.rpm('BUS INIT: ...ERROR'),
      throwsA(isA<ObdFailure>()),
    );
    expect(() => Ems700Protocol.rpm('DATA ERROR'), throwsA(isA<ObdFailure>()));
  });

  test(
    'different matching replies are rejected instead of choosing a value',
    () {
      final response =
          '${kwp([0x62, 0x10, 0xad, 1, 2])}\r${kwp([0x62, 0x10, 0xad, 3, 4])}';
      expect(() => Ems700Protocol.rpm(response), throwsA(malformed));
    },
  );

  test(
    'catalog retains all 49 recovered EMS700 definitions and unit codes',
    () {
      expect(ems700Sensors, hasLength(49));
      expect(ems700Sensors.map((sensor) => sensor.id).toSet(), hasLength(49));
      expect(
        ems700Sensors.map((sensor) => sensor.request).toSet(),
        hasLength(49),
      );
      expect(ems700Sensors.first.name, 'Engine temperature');
      expect(ems700Sensors.last.request, '22117A');
      expect(
        ems700Sensors.every((sensor) => sensor.request.startsWith('22')),
        isTrue,
      );
      expect(sensor('2210AD').formula, '(((B*255)+A)*(1))+(0)');
      expect(sensor('2210B1').unitCode, 69);
      expect(sensor('2210B1').unit, 'hPa');
      expect(
        sensor('2210AA').unit,
        isEmpty,
      ); // Source UN0 is None, not Celsius.
      expect(sensor('2210AF').unit, isEmpty);
      expect(sensor('2210B6').unit, 'ms');
      expect(sensor('2210B9').unit, 'V');
      expect(sensor('2210C8').unit, 'mV');
      expect(sensor('2210BC').unit, 'km/h');
    },
  );

  test('profile formulas, signs, division and byte-set fallback decode', () {
    expect(sensor('2210AA').decode([100]), 40);
    expect(sensor('2210B1').decode([200]), 1000);
    expect(sensor('2210B4').decode([1, 2]), closeTo(3.9, 0.00001));
    expect(sensor('2210B6').decode([1, 2]), 511 / 128);
    expect(sensor('221173').decode([1, 2]), closeTo(51100 / 1023, 0.00001));
    expect(sensor('2210D4').formula, isEmpty);
    expect(sensor('2210D4').decode([100]), 10);
    const signedSensor = Ems700Sensor(
      id: 0,
      name: 'signed byte-set',
      request: '2210AA',
      formula: '',
      unit: '',
      startByte: 1,
      byteLength: 2,
      signed: true,
      multiplier: 2,
      divisor: 4,
      offset: 3,
    );
    expect(signedSensor.decode([0, 0xff, 0xfe]), 2);
    expect(() => signedSensor.decode([0]), throwsA(malformed));
  });

  test('BIT follows the APK zero-based bit numbering', () {
    final adc = sensor('2210E8');
    expect(adc.decode([0, 1]), 0);
    expect(adc.decode([0, 2]), closeTo(256 * 0.004888, 0.00000001));
    expect(adc.decode([0, 4]), closeTo(512 * 0.004888, 0.00000001));
    expect(adc.decode([255, 6]), closeTo(1023 * 0.004888, 0.00000001));
  });

  test(
    'only the two malformed source formulas fail with complete sample data',
    () {
      final failures = <String>[];
      for (final definition in ems700Sensors) {
        try {
          expect(definition.decode([100, 3]).isFinite, isTrue);
        } on ObdFailure catch (failure) {
          expect(failure.reason, ObdFailureReason.malformedResponse);
          failures.add(definition.request);
        }
      }
      expect(failures, ['221169', '22116A']);
      expect(sensor('221169').formula, '(A*())+()');
      expect(() => sensor('2210AD').decode([1]), throwsA(malformed));
    },
  );

  test(
    'unsupported or unbounded formulas never execute and fail explicitly',
    () {
      for (final formula in [
        'A/0',
        'BIT(A,8)',
        'BIT(A,-1)',
        'A + unknown()',
        'A;exit()',
        '${List.filled(40, '(').join()}A${List.filled(40, ')').join()}',
      ]) {
        final definition = Ems700Sensor(
          id: 0,
          name: 'invalid',
          request: '2210AA',
          formula: formula,
          unit: '',
        );
        expect(
          () => definition.decode([1]),
          throwsA(malformed),
          reason: formula,
        );
      }
      expect(() => sensor('2210AA').decode([-1]), throwsA(malformed));
      expect(() => sensor('2210AA').decode([256]), throwsA(malformed));
    },
  );
}
