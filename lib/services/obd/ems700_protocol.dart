import '../../obd/obd_failure.dart';
import '../../obd/obd_parser.dart';

/// EMS700 definitions recovered from Car Scanner 2.2.21's Proton profile.
/// Formula letters index the complete data after the positive service/DID marker.
class Ems700Sensor {
  const Ems700Sensor({
    required this.id,
    required this.name,
    required this.request,
    required this.formula,
    required this.unit,
    this.unitCode = 0,
    this.startByte = 0,
    this.byteLength = 1,
    this.multiplier = 1,
    this.divisor = 1,
    this.offset = 0,
    this.signed = false,
  });

  final int id;
  final String name;
  final String request;
  final String formula;
  final String unit;
  final int unitCode;
  final int startByte;
  final int byteLength;
  final num multiplier;
  final num divisor;
  final num offset;
  final bool signed;

  double decode(List<int> data) {
    try {
      if (data.any((byte) => byte < 0 || byte > 255)) {
        throw const FormatException('Expected unsigned data bytes.');
      }
      final double result;
      if (formula.isNotEmpty) {
        // The source formula path does not truncate by SBI/DL. For example,
        // RPM has DL=1 but its formula uses both A and B.
        result = _Ems700Formula(formula, data).evaluate();
      } else {
        if (startByte < 0 ||
            byteLength < 1 ||
            byteLength > 4 ||
            startByte + byteLength > data.length ||
            divisor == 0) {
          throw const FormatException(
            'Incomplete EMS700 byte-set definition/data.',
          );
        }
        var value = 0;
        for (final byte in data.skip(startByte).take(byteLength)) {
          value = (value << 8) | byte;
        }
        if (signed && (value & (1 << (byteLength * 8 - 1))) != 0) {
          value -= 1 << (byteLength * 8);
        }
        result = (value * multiplier / divisor + offset).toDouble();
      }
      if (!result.isFinite) {
        throw const FormatException(
          'EMS700 formula produced a non-finite result.',
        );
      }
      return result;
    } on FormatException catch (error) {
      throw ObdFailure(
        'Cannot decode EMS700 sensor ${name.trim()}: ${error.message}',
        reason: ObdFailureReason.malformedResponse,
        command: request,
      );
    }
  }
}

/// Physical KWP2000 replies for ECU 01 and tester F1 with ATH1 enabled.
class Ems700Protocol {
  static List<int> payload(
    String response, {
    required String command,
    int minimumDataLength = 0,
  }) {
    final normalizedCommand = command.toUpperCase().replaceAll(
      RegExp(r'\s+'),
      '',
    );
    if (!RegExp(r'^[0-9A-F]{2}(?:[0-9A-F]{2})*$').hasMatch(normalizedCommand) ||
        minimumDataLength < 0) {
      throw ArgumentError(
        'Expected a hexadecimal diagnostic command and nonnegative data length.',
      );
    }
    final request = <int>[
      for (var i = 0; i < normalizedCommand.length; i += 2)
        int.parse(normalizedCommand.substring(i, i + 2), radix: 16),
    ];
    // The APK expects only 58 for Mode 18. Its request parameters are not
    // echoed. Mode 22 retains the complete 62 + two-byte DID marker.
    final marker = request.first == 0x18
        ? [0x58]
        : request.first == 0x14
        ? [0x54]
        : [(request.first + 0x40) & 0xff, ...request.skip(1)];
    List<int>? selected;
    Never fail(
      String detail, [
      ObdFailureReason reason = ObdFailureReason.malformedResponse,
    ]) {
      throw ObdFailure(
        'EMS700: $detail',
        reason: reason,
        command: normalizedCommand,
        rawResponse: response,
      );
    }

    for (final frame in ObdParser.payloads(response, normalizedCommand)) {
      if (frame.length < 5 ||
          (frame[0] & 0xc0) != 0x80 ||
          frame[1] != 0xf1 ||
          frame[2] != 0x01) {
        fail('expected a physical KWP reply from ECU 01 to tester F1.');
      }
      var start = 3;
      var length = frame[0] & 0x3f;
      if (length == 0) {
        length = frame[3];
        start = 4;
      }
      if (length == 0 || frame.length != start + length + 1) {
        fail('KWP payload length does not match the complete frame.');
      }
      final checksum =
          frame.take(frame.length - 1).fold<int>(0, (sum, byte) => sum + byte) &
          0xff;
      if (checksum != frame.last) fail('KWP checksum mismatch.');
      final body = frame.sublist(start, start + length);
      if (body[0] == 0x7f) {
        if (body.length != 3 || body[1] != request.first) {
          fail('malformed or unrelated negative diagnostic reply.');
        }
        fail(
          'ECU rejected service ${request.first.toRadixString(16).toUpperCase()} (NRC ${body[2].toRadixString(16).padLeft(2, '0').toUpperCase()}).',
          ObdFailureReason.ecuRejected,
        );
      }
      if (body.length < marker.length ||
          List.generate(
            marker.length,
            (index) => index,
          ).any((i) => body[i] != marker[i])) {
        fail('reply service/DID does not match $normalizedCommand.');
      }
      final data = body.sublist(marker.length);
      if (data.length < minimumDataLength) fail('sensor data is truncated.');
      if (selected != null &&
          (selected.length != data.length ||
              List.generate(
                data.length,
                (index) => index,
              ).any((i) => selected![i] != data[i]))) {
        fail('different matching replies are ambiguous.');
      }
      selected = data;
    }
    if (selected == null) fail('no matching ECU response.');
    return selected;
  }

  static double rpm(String response) => ems700Sensors
      .firstWhere((sensor) => sensor.request == '2210AD')
      .decode(payload(response, command: '2210AD', minimumDataLength: 2));

  /// KWP Mode 18 data is a count followed by two code bytes and one status byte
  /// per entry. Status bytes are retained on the wire and excluded from the SAE
  /// code conversion, matching Car Scanner's DecodeKWPMode18/DecodeRawCode.
  static List<String> dtcs(String response, {required String command}) {
    final normalizedCommand = command.toUpperCase().replaceAll(
      RegExp(r'\s+'),
      '',
    );
    if (normalizedCommand != '1800FF00' && normalizedCommand != '1802FF00') {
      throw ArgumentError.value(
        command,
        'command',
        'Unsupported EMS700 DTC read request.',
      );
    }
    final data = payload(
      response,
      command: normalizedCommand,
      minimumDataLength: 1,
    );
    final count = data.first;
    if (data.length != 1 + count * 3) {
      throw ObdFailure(
        'EMS700: Mode 18 DTC count does not match complete code/status triplets.',
        reason: ObdFailureReason.malformedResponse,
        command: normalizedCommand,
        rawResponse: response,
      );
    }
    final pairs = <int>[
      for (var index = 0; index < count; index++) ...[
        data[1 + index * 3],
        data[2 + index * 3],
      ],
    ];
    // Source DecodeRawCode uses the standard two-byte P/C/B/U representation.
    // Reuse CarCare's decoder to skip 0000 pairs and deduplicate/sort codes.
    final hex = pairs
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return ObdParser.dtcs('43$hex', can: false);
  }
}

/// Deliberately limited to the arithmetic and BIT calls present in this profile.
/// No target expressions are executed as code.
class _Ems700Formula {
  _Ems700Formula(this.source, this.data);
  final String source;
  final List<int> data;
  int position = 0;
  int terms = 0;

  double evaluate() {
    if (source.length > 512) {
      throw const FormatException('Formula is too long.');
    }
    final result = _expression(0);
    _space();
    if (position != source.length) {
      throw const FormatException('Unexpected formula token.');
    }
    return result;
  }

  void _space() {
    while (position < source.length && source.codeUnitAt(position) <= 32) {
      position++;
    }
  }

  bool _take(String token) {
    _space();
    if (!source.startsWith(token, position)) return false;
    position += token.length;
    return true;
  }

  void _expect(String token) {
    if (!_take(token)) {
      throw const FormatException('Missing formula punctuation.');
    }
  }

  double _expression(int depth) {
    var value = _product(depth);
    while (true) {
      if (_take('+')) {
        value += _product(depth);
      } else if (_take('-')) {
        value -= _product(depth);
      } else {
        return value;
      }
    }
  }

  double _product(int depth) {
    var value = _primary(depth);
    while (true) {
      if (_take('*')) {
        value *= _primary(depth);
      } else if (_take('/')) {
        final denominator = _primary(depth);
        if (denominator == 0) throw const FormatException('Division by zero.');
        value /= denominator;
      } else {
        return value;
      }
    }
  }

  double _primary(int depth) {
    if (depth > 32 || ++terms > 256) {
      throw const FormatException(
        'Formula complexity exceeds the profile limit.',
      );
    }
    if (_take('+')) return _primary(depth + 1);
    if (_take('-')) return -_primary(depth + 1);
    if (_take('(')) {
      final value = _expression(depth + 1);
      _expect(')');
      return value;
    }
    if (_take('BIT')) {
      _expect('(');
      final value = _expression(depth + 1);
      _expect(',');
      final bit = _expression(depth + 1);
      _expect(')');
      // REA: BITFunc.calculate/GetBit use 1 << bit without subtracting one.
      if (!value.isFinite ||
          value != value.truncateToDouble() ||
          value < 0 ||
          value > 255 ||
          !bit.isFinite ||
          bit != bit.truncateToDouble() ||
          bit < 0 ||
          bit > 7) {
        throw const FormatException(
          'BIT expects an unsigned byte and a zero-based bit 0..7.',
        );
      }
      return (value.toInt() & (1 << bit.toInt())) == 0 ? 0 : 1;
    }
    _space();
    if (position < source.length) {
      final letter = source.codeUnitAt(position);
      if (letter >= 65 && letter <= 90) {
        position++;
        final index = letter - 65;
        if (index >= data.length) {
          throw const FormatException('Sensor data is truncated.');
        }
        return data[index].toDouble();
      }
    }
    final number = RegExp(r'^(?:\d+(?:\.\d*)?|\.\d+)')
        .firstMatch(source.substring(position));
    if (number == null) {
      throw const FormatException('Expected a formula value.');
    }
    position += number[0]!.length;
    return double.parse(number[0]!);
  }
}

// Preserve the source formulas and names verbatim, including two malformed
// misfire formulas. Their decode failures remain visible instead of inventing values.
const List<Ems700Sensor> ems700Sensors = [
  Ems700Sensor(
    id: 12990000,
    name: 'Engine temperature',
    request: '2210AA',
    formula: '(A*(1))+(-60)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990001,
    name: 'Engine start temperature  ',
    request: '2210AB',
    formula: '(A*(1))+(-60)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990002,
    name: 'Intake air temperature  ',
    request: '2210AC',
    formula: '(A*(1))+(-60)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990003,
    name: 'Engine speed',
    request: '2210AD',
    formula: '(((B*255)+A)*(1))+(0)',
    unit: 'rpm',
    unitCode: 6,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990004,
    name: 'Engine speed setpoint  ',
    request: '2210AE',
    formula: '(((B*255)+A)*(1))+(0)',
    unit: 'rpm',
    unitCode: 6,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990005,
    name: 'Load ',
    request: '2210AF',
    formula: '(A*(0.005))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990006,
    name: 'Intake manifold pressure  ',
    request: '2210B1',
    formula: '(A*(5))+(0)',
    unit: 'hPa',
    unitCode: 69,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990007,
    name: 'Throttle Position Signal  ',
    request: '2210B3',
    formula: '(A*(0.39216))+(0)',
    unit: '%',
    unitCode: 14,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990008,
    name: 'Actual spark (Ignition angle) ',
    request: '2210B4',
    formula: '(((B*255)+A)*(-0.1))+(55)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990009,
    name: 'Injection time',
    request: '2210B6',
    formula: '(((B*255)+A)/(128))+(0)',
    unit: 'ms',
    unitCode: 44,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990010,
    name: 'Battery voltage',
    request: '2210B9',
    formula: '(A*(0.078431))+(0)',
    unit: 'V',
    unitCode: 10,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990011,
    name: 'Tank Purge pulse width ',
    request: '2210BB',
    formula: '(((B*255)+A)*(0.000061035))+(0)',
    unit: '%',
    unitCode: 14,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990012,
    name: 'Vehicle speed',
    request: '2210BC',
    formula: '(A*(1.2))+(0)',
    unit: 'km/h',
    unitCode: 1,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990013,
    name: 'Lambda control factor  ',
    request: '2210C4',
    formula: '(((B*255)+A)*(0.000030517))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990014,
    name: 'Lambda probe voltage: front probe',
    request: '2210C8',
    formula: '(((B*255)+A)*(1.0909))+(0)',
    unit: 'mV',
    unitCode: 49,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990015,
    name: 'Lambda probe voltage: rear probe',
    request: '2210CA',
    formula: '(((B*255)+A)*(1.0909))+(0)',
    unit: 'mV',
    unitCode: 49,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990016,
    name: 'Lambda Long-term adaption factor Area: Part load 1',
    request: '2210CC',
    formula: '(((B*255)+A)*(0.000030517))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990017,
    name: 'Lambda Long-term adaption factor Area: Part load 2',
    request: '2210CD',
    formula: '(((B*255)+A)*(0.000030517))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990018,
    name: 'Lambda Long-term adaption factor Area: Idle',
    request: '2210CE',
    formula: '(((B*255)+A)*(0.000030517))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990019,
    name: 'Anti-knock control Spark offset cyl.1',
    request: '2210D4',
    formula: '',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 0.1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990020,
    name: 'Anti-knock control Spark offset cyl.3',
    request: '2210D5',
    formula: '',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 0.1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990021,
    name: 'Anti-knock control Spark offset cyl.4',
    request: '2210D6',
    formula: '',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 0.1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990022,
    name: 'Anti-knock control Spark offset cyl.2',
    request: '2210D7',
    formula: '',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 0.1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990023,
    name: 'Signal noise criterion cyl. 1',
    request: '2210DC',
    formula: '(((B*255)+A)*(1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990024,
    name: 'Signal noise criterion cyl. 2',
    request: '2210DD',
    formula: '(((B*255)+A)*(1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990025,
    name: 'Signal noise criterion cyl. 3',
    request: '2210DE',
    formula: '(((B*255)+A)*(1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990026,
    name: 'Signal noise criterion cyl. 4',
    request: '2210DF',
    formula: '(((B*255)+A)*(1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990027,
    name: 'ADC engine temp. Input ',
    request: '2210E8',
    formula: '(A+(BIT(B,1)*256)+(BIT(B,2)*512))*0.004888',
    unit: 'V',
    unitCode: 10,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990028,
    name: 'ADC intake air temp. Input',
    request: '2210E9',
    formula: '(A+(BIT(B,1)*256)+(BIT(B,2)*512))*0.004888',
    unit: 'V',
    unitCode: 10,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990029,
    name: 'ADC Manifold pressure input ',
    request: '2210EA',
    formula: '(A+(BIT(B,1)*256)+(BIT(B,2)*512))*0.004888',
    unit: 'V',
    unitCode: 10,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990030,
    name: 'Catalyst Temperature',
    request: '2210EF',
    formula: '(A*(5))+(-60)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990031,
    name: 'Compression time cylinder1  ',
    request: '22111E',
    formula: '(((B*255)+A)*(0.018))+(0)',
    unit: 'ms',
    unitCode: 44,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990032,
    name: 'Compression time cylinder 3 ',
    request: '22111F',
    formula: '(((B*255)+A)*(0.018))+(0)',
    unit: 'ms',
    unitCode: 44,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990033,
    name: 'Compression time cylinder 4 ',
    request: '221120',
    formula: '(((B*255)+A)*(0.018))+(0)',
    unit: 'ms',
    unitCode: 44,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990034,
    name: 'Compression time cylinder 2 ',
    request: '221121',
    formula: '(((B*255)+A)*(0.018))+(0)',
    unit: 'ms',
    unitCode: 44,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990035,
    name: 'Counter: detected Cat. Damaging misfire cyl.1',
    request: '221167',
    formula: '(((B*255)+A)*(1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990036,
    name: 'Counter: detected Cat. Damaging misfire cyl.2',
    request: '221168',
    formula: '(((B*255)+A)*(1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990037,
    name: 'Counter: detected Cat. Damaging misfire cyl.3',
    request: '221169',
    formula: '(A*())+()',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990038,
    name: 'Counter: detected Cat. Damaging misfire cyl.4',
    request: '22116A',
    formula: '(A*())+()',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990039,
    name: 'Crankshaft revolution counter  ',
    request: '22116B',
    formula: '(A*(1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990040,
    name: 'Cat. Damaging misfire potential ',
    request: '22116C',
    formula: '(((B*255)+A)*(0.1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990041,
    name: 'Cat. Damage Limit value ',
    request: '22116D',
    formula: '(((B*255)+A)*(0.1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990042,
    name: 'VAKW average cyl.1 ',
    request: '22116E',
    formula: '(((B*255)+A)*(0.1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990043,
    name: 'VAKW average cyl.2 ',
    request: '22116F',
    formula: '(((B*255)+A)*(0.1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990044,
    name: 'VAKW average cyl.3 ',
    request: '221170',
    formula: '(((B*255)+A)*(0.1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990045,
    name: 'VAKW average cyl.4 ',
    request: '221171',
    formula: '(((B*255)+A)*(0.1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990046,
    name: 'Short term adaptation predetermination ',
    request: '221172',
    formula: '(A*(1))+(0)',
    unit: '',
    unitCode: 0,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990047,
    name: 'Pedal setpoint',
    request: '221173',
    formula: '(((B*255)+A)*(100/1023))+(0)',
    unit: '%',
    unitCode: 14,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
  Ems700Sensor(
    id: 12990048,
    name: 'Diagnosis distance counter  ',
    request: '22117A',
    formula: '(((B*255)+A)*(1))+(0)',
    unit: 'km',
    unitCode: 3,
    startByte: 0,
    byteLength: 1,
    multiplier: 1,
    divisor: 1,
    offset: 0,
    signed: false,
  ),
];
