import 'obd_failure.dart';

class ObdParser {
  static List<String> lines(String response, String command) => response
      .toUpperCase()
      .replaceAll('>', '')
      .split(RegExp(r'[\r\n]+'))
      .map((s) => s.trim())
      .where(
        (s) =>
            s.isNotEmpty &&
            s.replaceAll(RegExp(r'\s+'), '') != command.toUpperCase(),
      )
      .toList();

  static ObdFailure _failure(
    String message,
    String response, {
    ObdFailureReason reason = ObdFailureReason.malformedResponse,
    String? command,
  }) => ObdFailure(
    message,
    reason: reason,
    command: command,
    rawResponse: response,
  );

  static final _busInit = RegExp(r'^BUS\s+INIT\s*:?\s*(?:\.+\s*)?(.*)$');
  static final _success = RegExp(r'^OK(?:\s+|$)');
  static final _busError = RegExp(r'^ERROR(?:\s+|$)');

  static void checkErrors(String response, {String? command}) {
    final text = response.toUpperCase();
    final rows = lines(response, command ?? '');
    for (var i = 0; i < rows.length; i++) {
      final line = rows[i].replaceFirst(RegExp(r'^SEARCHING\.\.\.\s*'), '');
      final match = _busInit.firstMatch(line);
      if (match == null) continue;
      final outcome = match[1]!.trim();
      if (_busError.hasMatch(outcome) ||
          outcome.isEmpty &&
              i + 1 < rows.length &&
              _busError.hasMatch(
                rows[i + 1].replaceFirst(RegExp(r'^\.+\s*'), ''),
              )) {
        throw _failure(
          'Vehicle bus initialization failed. Check ignition, diagnostic wiring and adapter compatibility; try a verified vehicle profile.',
          response,
          reason: ObdFailureReason.busInitializationFailed,
          command: command,
        );
      }
    }
    if (text.contains('UNABLE TO CONNECT')) {
      throw _failure(
        'Generic OBD discovery failed: UNABLE TO CONNECT. Check ignition and adapter compatibility; try a verified vehicle profile.',
        response,
        reason: ObdFailureReason.ecuDiscoveryFailed,
        command: command,
      );
    }
    if (text.contains('NO DATA')) {
      throw _failure(
        'ECU returned NO DATA. Check ignition and vehicle OBD support; retry or reconnect.',
        response,
        reason: ObdFailureReason.noData,
        command: command,
      );
    }
    for (final error in [
      'CAN ERROR',
      'BUS ERROR',
      'STOPPED',
      'BUFFER FULL',
      'DATA ERROR',
      'RX ERROR',
      'FB ERROR',
      'LV RESET',
      '?',
    ]) {
      if (text.contains(error)) {
        throw _failure(
          'ELM/ECU error: $error. Check scanner compatibility, power and ignition, then reconnect.',
          response,
          reason: error == '?'
              ? ObdFailureReason.commandRejected
              : ObdFailureReason.ecuRejected,
          command: command,
        );
      }
    }
  }

  /// Removes only recognised adapter status text. BUS INIT success may be on
  /// the same line or on the following line; incomplete status is not data.
  static List<String> _payloadLines(String response, String command) {
    final rows = lines(response, command);
    final data = <String>[];
    var waitingForBusResult = false;
    for (var line in rows) {
      line = line.replaceFirst(RegExp(r'^SEARCHING\.\.\.\s*'), '').trim();
      if (line.isEmpty) continue;
      final bus = _busInit.firstMatch(line);
      if (bus != null) {
        if (waitingForBusResult) {
          throw _failure(
            'Malformed response: vehicle bus initialization has no result.',
            response,
            command: command,
          );
        }
        line = bus[1]!.trim();
        if (line.isEmpty) {
          waitingForBusResult = true;
          continue;
        }
        if (!_success.hasMatch(line)) {
          throw _failure(
            'Malformed response: unrecognized vehicle bus initialization status.',
            response,
            command: command,
          );
        }
        line = line.replaceFirst(_success, '').trim();
      } else if (waitingForBusResult) {
        line = line.replaceFirst(RegExp(r'^\.+\s*'), '');
        if (!_success.hasMatch(line)) {
          throw _failure(
            'Malformed response: vehicle bus initialization has no OK result.',
            response,
            command: command,
          );
        }
        waitingForBusResult = false;
        line = line.replaceFirst(_success, '').trim();
      }
      if (line.isNotEmpty) data.add(line);
    }
    if (waitingForBusResult) {
      throw _failure(
        'Malformed response: incomplete vehicle bus initialization status.',
        response,
        command: command,
      );
    }
    return data;
  }

  /// Header-free, CAN-autoformatted ELM payloads. Numbered multiline replies
  /// are reassembled by frame number and declared hexadecimal byte length.
  /// Unexpected headers/PCI are rejected rather than guessed away.
  static List<List<int>> payloads(String response, String command) {
    checkErrors(response, command: command);
    final result = <List<int>>[];
    int? expectedLength;
    List<int>? frames;
    int nextFrame = 0;
    void malformed(String message) =>
        throw _failure(message, response, command: command);
    void finish() {
      if (frames == null) return;
      if (expectedLength == null || frames!.length < expectedLength!) {
        malformed(
          'Malformed response: incomplete multiline payload. Reconnect and retry.',
        );
      }
      if (frames!.skip(expectedLength!).any((b) => b != 0)) {
        malformed('Malformed response: extra bytes beyond multiline length.');
      }
      result.add(frames!.take(expectedLength!).toList());
      frames = null;
      expectedLength = null;
    }

    for (final line in _payloadLines(response, command)) {
      if (RegExp(r'^[0-9A-F]{3}$').hasMatch(line)) {
        finish();
        if (expectedLength != null) {
          malformed('Malformed response: multiline length without frames.');
        }
        expectedLength = int.parse(line, radix: 16);
        continue;
      }
      final numbered = RegExp(r'^([0-9A-F]+):\s*(.*)$').firstMatch(line);
      if (numbered != null) {
        final number = int.parse(numbered[1]!, radix: 16);
        if (number == 0) {
          if (frames != null) finish();
          frames = [];
          nextFrame = 0;
        }
        if (frames == null || number != nextFrame++) {
          malformed(
            'Malformed response: missing or out-of-order ELM frame. Reconnect.',
          );
        }
        frames!.addAll(_hex(numbered[2]!, response, command));
      } else {
        if (frames != null) finish();
        if (expectedLength != null) {
          malformed('Malformed response: multiline length without frames.');
        }
        result.add(_hex(line, response, command));
      }
    }
    finish();
    if (expectedLength != null || result.isEmpty) {
      malformed(
        'Malformed response: no complete OBD payload. Check ELM formatting and reconnect.',
      );
    }
    return result;
  }

  static List<int> _hex(String line, String response, String command) {
    final hex = line.replaceAll(RegExp(r'\s+'), '');
    if (hex.isEmpty ||
        hex.length.isOdd ||
        !RegExp(r'^[0-9A-F]+$').hasMatch(hex)) {
      throw _failure(
        'Malformed response: expected hexadecimal bytes with headers off. Reconnect.',
        response,
        command: command,
      );
    }
    return [
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ];
  }

  static List<List<int>> pid(String response, int pid, int bytes) {
    final command = '01${pid.toRadixString(16).padLeft(2, '0').toUpperCase()}';
    final all = payloads(response, command);
    final matches = <List<int>>[];
    for (final data in all) {
      if (data.length == 3 && data[0] == 0x7f && data[1] == 0x01) {
        throw _failure(
          'ECU rejected Mode 01 (NRC ${data[2].toRadixString(16).toUpperCase()}). Check vehicle support.',
          response,
          reason: ObdFailureReason.ecuRejected,
          command: command,
        );
      }
      if (data.length < 2 ||
          data[0] != 0x41 ||
          data[1] != pid ||
          data.length != bytes + 2) {
        throw _failure(
          'Malformed response: wrong Mode/PID or payload length. Reconnect.',
          response,
          command: command,
        );
      }
      matches.add(data.sublist(2));
    }
    return matches;
  }

  static bool supported(String response, int base, int requested) {
    final offset = requested - base;
    if (offset < 1 || offset > 32) {
      throw ArgumentError('PID outside support bitmap');
    }
    return pid(response, base, 4).any((data) {
      final mask = (data[0] << 24) | (data[1] << 16) | (data[2] << 8) | data[3];
      return mask & (1 << (32 - offset)) != 0;
    });
  }

  static double rpm(String response) {
    final data = pid(response, 0x0c, 2).first;
    return (data[0] * 256 + data[1]) / 4;
  }

  static double fuel(String response) =>
      pid(response, 0x2f, 1).first[0] * 100 / 255;

  static double speed(String response) =>
      pid(response, 0x0d, 1).first[0].toDouble();

  static void dtcClearAcknowledgement(String response) {
    for (final payload in payloads(response, '04')) {
      if (payload.length == 3 && payload[0] == 0x7f && payload[1] == 0x04) {
        throw _failure(
          'The ECU rejected DTC clearing.',
          response,
          reason: ObdFailureReason.ecuRejected,
          command: '04',
        );
      }
      if (payload.first != 0x44 || payload.skip(1).any((b) => b != 0)) {
        throw _failure(
          'DTC clearing was not acknowledged by the ECU.',
          response,
          command: '04',
        );
      }
    }
  }

  static List<String> dtcs(
    String response, {
    required bool can,
    String mode = '03',
  }) {
    final codes = <String>{};
    final service = int.parse(mode, radix: 16);
    for (final data in payloads(response, mode)) {
      if (data.length == 3 && data[0] == 0x7f && data[1] == service) {
        throw _failure(
          'ECU rejected Mode 03 (NRC ${data[2].toRadixString(16).toUpperCase()}).',
          response,
          reason: ObdFailureReason.ecuRejected,
          command: '03',
        );
      }
      void malformed(String message) =>
          throw _failure(message, response, command: '03');
      if (data.first != service + 0x40) {
        malformed('Malformed Mode 03 response: expected 43.');
      }
      final start = can ? 2 : 1;
      if (data.length < start || (data.length - start).isOdd) {
        malformed('Malformed Mode 03 response: incomplete DTC pair/count.');
      }
      final count = can ? data[1] : (data.length - 1) ~/ 2;
      if (start + count * 2 > data.length) {
        malformed('Malformed Mode 03 response: DTC count exceeds payload.');
      }
      for (var i = start; i < start + count * 2; i += 2) {
        final a = data[i], b = data[i + 1];
        if (a == 0 && b == 0) continue;
        codes.add(
          '${'PCBU'[a >> 6]}${(a >> 4) & 3}${(a & 15).toRadixString(16).toUpperCase()}${b.toRadixString(16).padLeft(2, '0').toUpperCase()}',
        );
      }
      if (can && data.skip(start + count * 2).any((b) => b != 0)) {
        malformed('Malformed Mode 03 response: nonzero data after DTC count.');
      }
    }
    return codes.toList()..sort();
  }
}
