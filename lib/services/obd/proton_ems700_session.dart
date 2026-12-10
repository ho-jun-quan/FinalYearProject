import 'dart:async';

import '../../models/obd_vehicle_profile.dart';
import '../../obd/obd_failure.dart';
import '../../obd/obd_parser.dart';
import '../../obd/obd_session.dart';
import '../../obd/dtc_scan.dart';
import 'ems700_protocol.dart';

/// EMS700 manufacturer definitions over the existing ELM327 K-line transport.
/// No standard Mode 01 discovery, fuel PID or Mode 03 fallback is used.
class ProtonEms700Session extends ObdSession {
  @override
  Future<DtcScan> retrieveDtcScan() async => DtcScan(
    statuses: {
      for (final code in await retrieveDtcs()) code: {DtcStatus.unknown},
    },
    successfulScopes: {DtcStatus.unknown},
    limitations: [
      'EMS700 Mode 18 status bytes have no verified confirmation mapping. '
          'Faults are shown with unknown status and cannot sound a confirmed-DTC alarm.',
    ],
  );
  ProtonEms700Session(
    super.channel, {
    this.keepAliveInterval = const Duration(milliseconds: 2500),
    this.onFailure,
    this.log,
  });

  final Duration keepAliveInterval;
  final void Function(Object)? onFailure;
  final void Function(String)? log;
  final Map<int, ObdReading> sensorReadings = {};
  Timer? _keepAlive;
  Future<void> _tail = Future.value();
  int _generation = 0;
  int _operations = 0;
  bool _disposed = false;
  bool _connected = false;
  bool _initializing = false;

  @override
  bool get dtcAvailable => _connected && !_disposed;

  Future<T> _serialize<T>(Future<T> Function() operation) {
    _operations++;
    _keepAlive?.cancel();
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result.whenComplete(() {
      _operations--;
      if (_operations == 0) _scheduleKeepAlive();
    });
  }

  void _check(int generation) {
    if (_disposed || generation != _generation) {
      throw const ObdFailure(
        'EMS700 operation cancelled.',
        reason: ObdFailureReason.cancelled,
      );
    }
    if (!channel.valid || !channel.transport.connected) {
      throw const ObdFailure(
        'EMS700 transport ended. Reconnect.',
        reason: ObdFailureReason.transportLost,
      );
    }
  }

  Future<T> _exchange<T>(
    String command,
    ObdStage stage,
    T Function(String) parse,
    int generation, {
    Duration? timeout,
  }) async {
    try {
      _check(generation);
      final response = await channel.command(
        command,
        stage: stage,
        timeout: timeout,
      );
      _check(generation);
      if (command != 'ATZ' &&
          RegExp(
            r'ELM327|LV\s+RESET',
            caseSensitive: false,
          ).hasMatch(response)) {
        channel.cancel();
        _connected = ecuVerified = false;
        _keepAlive?.cancel();
        throw const ObdFailure(
          'The ELM adapter reset. Open a fresh connection and repeat EMS700 initialization.',
          reason: ObdFailureReason.elmVerificationFailed,
        );
      }
      return parse(response);
    } catch (error) {
      throw channel.contextualize(error, command, stage);
    }
  }

  @override
  Future<void> initialize() async {
    if (_disposed || _initializing) {
      throw const ObdFailure(
        'EMS700 session is initializing or disposed.',
        reason: ObdFailureReason.commandRejected,
      );
    }
    if (keepAliveInterval <= Duration.zero) {
      throw ArgumentError('Keepalive interval must be positive.');
    }
    _initializing = true;
    _connected = false;
    _keepAlive?.cancel();
    final generation = ++_generation;
    elmVerified = ecuVerified = ecuEvidenceObserved = false;
    sensorReadings.clear();
    rpmSupport = speedSupport = fuelSupport = PidSupport.unknown;
    vehicleProtocol = identity = '';
    dtcLimitation = null;
    const essentialAt = {
      'ATE0',
      'ATH1',
      'ATS0',
      'ATSP5',
      'ATIB10',
      'ATSH8101F1',
    };
    try {
      await _serialize(() async {
        for (final command in OBDProfileConfig.ems700Initialization) {
          if (command == '2210AD') {
            final reading = await _exchange(
              command,
              ObdStage.ecuDiscovery,
              Ems700Protocol.rpm,
              generation,
              timeout: const Duration(seconds: 15),
            );
            sensorReadings[12990003] = ObdReading(
              reading,
              'rpm',
              DateTime.now(),
            );
            ecuVerified = ecuEvidenceObserved = true;
          } else if (command == 'ATZ') {
            await _exchange(command, ObdStage.adapterInitialization, (reply) {
              ObdParser.checkErrors(reply, command: command);
              if (!RegExp('ELM327', caseSensitive: false).hasMatch(reply)) {
                throw ObdFailure(
                  'Reset did not identify an ELM327-compatible adapter.',
                  reason: ObdFailureReason.elmVerificationFailed,
                  rawResponse: reply,
                );
              }
              identity = ObdParser.lines(reply, command).join('\n');
              elmVerified = true;
            }, generation);
          } else if (command.startsWith('AT') && command != 'ATFI') {
            await _exchange(command, ObdStage.adapterInitialization, (reply) {
              // Car Scanner records unsupported AT settings and continues.
              // CarCare additionally requires the address/protocol essentials.
              if (essentialAt.contains(command)) {
                ObdParser.checkErrors(reply, command: command);
              }
              final ok = ObdParser.lines(reply, command).contains('OK');
              if (!ok && essentialAt.contains(command)) {
                throw ObdFailure(
                  'Adapter did not acknowledge EMS700 setting $command.',
                  reason: ObdFailureReason.commandRejected,
                  rawResponse: reply,
                );
              }
              if (!ok) {
                log?.call(
                  'EMS700 compatibility note: $command was not acknowledged; final ECU check still required.',
                );
              }
            }, generation);
          } else {
            // The APK tolerates complete ECU rejections during wake-up/session
            // setup. A transport timeout still invalidates this channel.
            await _exchange(
              command,
              ObdStage.ecuDiscovery,
              (reply) {
                log?.call(
                  'EMS700 initialization $command completed; final 2210AD verifies the ECU.',
                );
              },
              generation,
              timeout: const Duration(seconds: 15),
            );
          }
        }
        await _exchange('ATDPN', ObdStage.protocolIdentification, (reply) {
          ObdParser.checkErrors(reply, command: 'ATDPN');
          final protocol = ObdParser.lines(reply, 'ATDPN').join().trim();
          if (!RegExp(r'^A?5$').hasMatch(protocol)) {
            throw ObdFailure(
              'EMS700 requires KWP protocol 5; adapter reported $protocol.',
              reason: ObdFailureReason.protocolUnsupported,
              rawResponse: reply,
            );
          }
          vehicleProtocol = protocol;
        }, generation);
        rpmSupport = PidSupport.supported;
        speedSupport = PidSupport.supported;
        fuelSupport = PidSupport.unsupported;
        _connected = true;
      });
      await refreshMetadata();
    } catch (error) {
      _connected = ecuVerified = false;
      _keepAlive?.cancel();
      rethrow;
    } finally {
      _initializing = false;
      _scheduleKeepAlive();
    }
  }

  Future<double> _read(Ems700Sensor sensor, int generation, ObdStage stage) =>
      _exchange(
        sensor.request,
        stage,
        (response) => sensor.decode(
          Ems700Protocol.payload(response, command: sensor.request),
        ),
        generation,
      );

  @override
  Future<void> refreshMetadata() async {
    if (!channel.valid || !channel.transport.connected) return;
    final generation = _generation;
    await _serialize(() async {
      for (final command in ['ATRV', 'ATDP']) {
        try {
          final value = await _exchange(command, ObdStage.diagnostics, (reply) {
            ObdParser.checkErrors(reply, command: command);
            final text = ObdParser.lines(reply, command).join(' ').trim();
            if (text.isEmpty ||
                text == 'OK' ||
                command == 'ATRV' &&
                    !RegExp(r'^\d+(?:\.\d+)?\s*V$').hasMatch(text)) {
              throw ObdFailure(
                'Optional $command metadata was not recognized.',
                reason: ObdFailureReason.malformedResponse,
                rawResponse: reply,
              );
            }
            return text;
          }, generation);
          metadataErrors.remove(command);
          if (command == 'ATRV') {
            adapterVoltage = value;
          } else {
            protocolDescription = value;
          }
        } on ObdFailure catch (failure) {
          metadataErrors[command] = failure;
          if (!channel.valid || _disposed || generation != _generation) rethrow;
        }
      }
    });
  }

  Future<ObdReading> readSensor(int id) async {
    final sensor = ems700Sensors.singleWhere((sensor) => sensor.id == id);
    final generation = _generation;
    try {
      if (!_connected || _initializing) {
        throw const ObdFailure(
          'Initialize EMS700 before reading sensors.',
          reason: ObdFailureReason.ecuDiscoveryFailed,
        );
      }
      final value = await _serialize(
        () => _read(sensor, generation, ObdStage.liveData),
      );
      _check(generation);
      ecuVerified = ecuEvidenceObserved = true;
      final reading = ObdReading(value, sensor.unit, DateTime.now());
      sensorReadings[id] = reading;
      return reading;
    } catch (error) {
      final failure = error is ObdFailure
          ? error
          : ObdFailure(
              error.toString(),
              reason: ObdFailureReason.malformedResponse,
            );
      if (!_disposed && generation == _generation) {
        ecuVerified = false;
        if (!channel.valid || !channel.transport.connected) _fail(failure);
      }
      final reading = ObdReading(
        null,
        sensor.unit,
        DateTime.now(),
        error: failure.toString(),
        failure: failure,
      );
      if (!_disposed && generation == _generation) sensorReadings[id] = reading;
      return reading;
    }
  }

  @override
  Future<ObdReading> readRpm() => readSensor(12990003);

  @override
  Future<ObdReading> readSpeed() => readSensor(12990012);

  @override
  Future<ObdReading> readFuel() async =>
      ObdReading(null, '%', DateTime.now(), unsupported: true);

  @override
  Future<List<String>> retrieveDtcs() async {
    final generation = _generation;
    if (!_connected || _initializing || _disposed) {
      throw const ObdFailure(
        'Initialize EMS700 before reading DTCs.',
        reason: ObdFailureReason.ecuDiscoveryFailed,
        stage: ObdStage.dtcRead,
      );
    }
    try {
      return await _serialize(() async {
        ObdFailure? firstFailure;
        for (final command in ['1800FF00', '1802FF00']) {
          try {
            final codes = await _exchange(
              command,
              ObdStage.dtcRead,
              (reply) => Ems700Protocol.dtcs(reply, command: command),
              generation,
            );
            ecuVerified = ecuEvidenceObserved = true;
            dtcLimitation = firstFailure == null
                ? null
                : 'DTCs read using $command after the first Mode 18 query was rejected. '
                      'See the transcript for the query scope and replies.';
            return codes;
          } on ObdFailure catch (failure) {
            // Only a completed reply is eligible for the second read query.
            // Transport timeout/reset/cancel requires fresh initialization.
            if (_disposed ||
                generation != _generation ||
                !channel.valid ||
                !channel.transport.connected) {
              rethrow;
            }
            firstFailure ??= failure;
            if (command == '1802FF00') rethrow;
          }
        }
        throw StateError('No EMS700 DTC query executed.');
      });
    } catch (error) {
      if (!_disposed && generation == _generation) {
        ecuVerified = false;
        if (!channel.valid || !channel.transport.connected) _fail(error);
      }
      rethrow;
    }
  }

  void _scheduleKeepAlive() {
    _keepAlive?.cancel();
    if (_disposed ||
        !_connected ||
        _initializing ||
        _operations != 0 ||
        !channel.valid) {
      return;
    }
    final generation = _generation;
    _keepAlive = Timer(keepAliveInterval, () {
      unawaited(
        _serialize(() async {
          if (!_connected || _disposed || generation != _generation) return;
          try {
            final rpm = ems700Sensors.singleWhere((s) => s.id == 12990003);
            await _read(rpm, generation, ObdStage.diagnostics);
            ecuVerified = ecuEvidenceObserved = true;
          } catch (error) {
            if (!_disposed && generation == _generation) _fail(error);
          }
        }),
      );
    });
  }

  @override
  bool get canClearDtcs =>
      dtcAvailable && channel.allowedCommands.contains('14FF00');

  @override
  Future<void> clearDtcs() async {
    final generation = _generation;
    if (!_connected || _initializing || _disposed || !canClearDtcs) {
      throw StateError('Connect the EMS700 ECU before clearing DTCs.');
    }
    // Group clearing candidate recovered from CarScanner's KWP command list.
    // Do not guess additional commands or retry a destructive request on timeout.
    await _serialize(
      () => _exchange<void>('14FF00', ObdStage.dtcClear, (reply) {
        final payload = Ems700Protocol.payload(reply, command: '14FF00');
        if (payload.isNotEmpty &&
            !(payload.length == 2 &&
                payload[0] == 0xff &&
                payload[1] == 0x00)) {
          throw const ObdFailure(
            'Unexpected KWP DTC-clear acknowledgement.',
            reason: ObdFailureReason.malformedResponse,
            command: '14FF00',
          );
        }
      }, generation),
    );
  }

  void _fail(Object failure) {
    _connected = ecuVerified = false;
    _keepAlive?.cancel();
    onFailure?.call(failure);
  }

  void cancel() {
    ++_generation;
    _connected = ecuVerified = false;
    _keepAlive?.cancel();
    channel.cancel();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    cancel();
    _disposed = true;
  }
}
