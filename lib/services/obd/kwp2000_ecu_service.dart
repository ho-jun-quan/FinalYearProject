import 'dart:async';
import 'dart:typed_data';

import '../../bluetooth/transport.dart';
import '../../models/obd_vehicle_profile.dart';
import '../../obd/command_record.dart';
import '../../obd/elm_channel.dart';
import '../../obd/obd_failure.dart';
import '../../obd/obd_parser.dart';
import '../../obd/obd_session.dart';
import 'legacy_obd_parser.dart';

enum ECUConnectionState { disconnected, initializing, connected, error }

/// Profile-driven ELM service. The adapter performs the physical fast/slow
/// initialization when 0100 is sent; a Bluetooth sink cannot pulse the K-line.
/// Uses ElmChannel's prompt buffer and serial command queue for raw streams too.
class KWP2000ECUService extends ObdSession {
  factory KWP2000ECUService({
    required Stream<List<int>> input,
    required Sink<List<int>> output,
    OBDProfileConfig config = OBDProfileConfig.protonCamproEms700,
    Duration timeout = const Duration(seconds: 8),
    void Function(String)? log,
    void Function(CommandRecord)? onRecord,
    void Function(Object)? onFailure,
  }) {
    final transport = _StreamScannerTransport(input, output);
    final channel = ElmChannel(
      transport,
      timeout: timeout,
      log: log,
      onRecord: onRecord,
      // A healthy raw stream may be reinitialized for any supported profile.
      allowedCommands: {
        for (final profile in OBDProfileConfig.values)
          ...profile.allowedCommands,
      },
    );
    return KWP2000ECUService._(
      channel,
      config: config,
      ownsChannel: true,
      onFailure: onFailure,
    );
  }

  KWP2000ECUService.fromChannel(
    ElmChannel channel, {
    OBDProfileConfig config = OBDProfileConfig.protonCamproEms700,
    void Function(Object)? onFailure,
  }) : this._(channel, config: config, onFailure: onFailure);

  KWP2000ECUService._(
    super.channel, {
    required this._config,
    this._ownsChannel = false,
    this.onFailure,
  }) {
    _connection = channel.transport.connectionChanges.listen((connected) {
      if (!connected && !_disposed) {
        _failSession(
          const ObdFailure(
            'Scanner disconnected. Open a fresh connection before retrying.',
            reason: ObdFailureReason.transportLost,
          ),
          notify: true,
        );
      }
    });
  }

  OBDProfileConfig _config;
  OBDProfileConfig get config => _config;
  final bool _ownsChannel;
  final void Function(Object)? onFailure;
  late final StreamSubscription<bool> _connection;
  ECUConnectionState _state = ECUConnectionState.disconnected;
  ECUConnectionState get state => _state;
  ObdFailure? lastFailure;
  Timer? _keepAlive;
  Future<void> _tail = Future.value();
  int _operations = 0;
  int _generation = 0;
  bool _disposed = false;
  bool _initializing = false;
  bool _keepAliveEnabled = false;
  bool _keepAliveDue = false;
  bool _legacyDtcAvailable = false;
  bool get _generic => _config.profile == VehicleProfile.genericAuto;

  @override
  bool get dtcAvailable => _generic ? super.dtcAvailable : _legacyDtcAvailable;

  Future<T> _serialize<T>(Future<T> Function() action) {
    _operations++;
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result.whenComplete(() {
      _operations--;
      if (_operations == 0 && _keepAliveDue) _sendKeepAliveIfIdle();
    });
  }

  void _checkAttempt(int generation) {
    if (_disposed || generation != _generation) {
      throw const ObdFailure(
        'ECU operation cancelled.',
        reason: ObdFailureReason.cancelled,
      );
    }
    if (!channel.valid || !channel.transport.connected) {
      throw const ObdFailure(
        'ELM channel is invalid. Reconnect using a fresh stream.',
        reason: ObdFailureReason.transportLost,
      );
    }
  }

  void _validateConfig(OBDProfileConfig config) {
    if (config.profile == VehicleProfile.protonEms700CarScanner) {
      throw const ObdFailure(
        'Use ProtonEms700Session for the recovered EMS700 manufacturer profile.',
        reason: ObdFailureReason.protocolUnsupported,
      );
    }
    try {
      config.validate();
    } on ArgumentError {
      throw const ObdFailure(
        'Unsupported profile settings or invalid timing budget.',
        reason: ObdFailureReason.protocolUnsupported,
        stage: ObdStage.adapterInitialization,
      );
    }
    if (!channel.allowedCommands.containsAll(config.allowedCommands)) {
      throw const ObdFailure(
        'Channel policy does not support this profile. Open a fresh channel with the selected profile policy.',
        reason: ObdFailureReason.commandRejected,
        stage: ObdStage.adapterInitialization,
      );
    }
  }

  @override
  Future<void> initialize() => connectAndInitialize();

  Future<void> connectAndInitialize({OBDProfileConfig? config}) async {
    if (_initializing || _disposed) {
      throw const ObdFailure(
        'ECU service is initializing or disposed.',
        reason: ObdFailureReason.commandRejected,
        stage: ObdStage.adapterInitialization,
      );
    }
    final next = config ?? _config;
    _validateConfig(next);
    stopKeepAliveLoop();
    final generation = ++_generation;
    _initializing = true;
    _state = ECUConnectionState.initializing;
    try {
      await _serialize(() async {
        _checkAttempt(generation);
        _config = next;
        _resetEvidence();
        if (_generic) {
          await super.initializeAdapter();
          await _ack('ATSP0', ObdStage.adapterInitialization, generation);
          await super.discoverEcu(timeout: _config.discoveryTimeout);
          await super.refreshMetadata();
        } else {
          await _initializeLegacy(generation);
        }
        _checkAttempt(generation);
        _state = ECUConnectionState.connected;
      });
      startKeepAliveLoop();
    } catch (error) {
      if (!_disposed && generation == _generation) {
        // A completed ECU failure can leave Bluetooth/ELM usable. Collect
        // optional evidence without replacing the original handshake failure.
        if (elmVerified && channel.valid && channel.transport.connected) {
          try {
            await super.refreshMetadata();
          } on ObdFailure {
            // Metadata records its own limitation, including poisoned timeout.
          }
        }
        _failSession(_typed(error));
      }
      rethrow;
    } finally {
      _initializing = false;
    }
  }

  void _resetEvidence() {
    elmVerified = ecuVerified = ecuEvidenceObserved = false;
    rpmSupport = speedSupport = fuelSupport = PidSupport.unknown;
    fuelSupportError = null;
    _legacyDtcAvailable = false;
    dtcLimitation = null;
    can = false;
    identity = vehicleProtocol = '';
    adapterVoltage = protocolDescription = null;
    metadataErrors.clear();
    lastFailure = null;
  }

  Future<T> _parsed<T>(
    String command,
    ObdStage stage,
    T Function(String) parse,
    int generation, {
    Duration? timeout,
  }) async {
    try {
      _checkAttempt(generation);
      if (!command.startsWith('AT')) _noteBusActivity();
      final response = await channel.command(
        command,
        stage: stage,
        timeout: timeout,
      );
      _checkAttempt(generation);
      return parse(response);
    } catch (error) {
      throw channel.contextualize(error, command, stage);
    }
  }

  Future<void> _ack(String command, ObdStage stage, int generation) =>
      _parsed(command, stage, (response) {
        ObdParser.checkErrors(response, command: command);
        if (!ObdParser.lines(response, command).contains('OK')) {
          throw ObdFailure(
            'Adapter rejected $command for ${_config.label}.',
            reason: ObdFailureReason.commandRejected,
            rawResponse: response,
          );
        }
      }, generation);

  String _payload(String response, String command) =>
      LegacyObdParser.normalize(response, config: _config, command: command);

  Future<void> _initializeLegacy(int generation) async {
    await _parsed('ATZ', ObdStage.adapterInitialization, (response) {
      ObdParser.checkErrors(response, command: 'ATZ');
      if (!RegExp(r'ELM327', caseSensitive: false).hasMatch(response)) {
        throw ObdFailure(
          'Adapter reset did not return an ELM327 identity.',
          reason: ObdFailureReason.elmVerificationFailed,
          rawResponse: response,
        );
      }
    }, generation);
    if (_config.profile == VehicleProfile.toyotaKwp5Baud) {
      // ATZ may restore a previously persisted custom header or init settings.
      // The APK uses ATD before ATSP4; keep those ELM protocol defaults here.
      await _ack('ATD', ObdStage.adapterInitialization, generation);
    }
    for (final command in ['ATE0', 'ATL0', 'ATH1']) {
      await _ack(command, ObdStage.adapterInitialization, generation);
    }
    identity = await _parsed('ATI', ObdStage.adapterInitialization, (response) {
      ObdParser.checkErrors(response, command: 'ATI');
      final identity = ObdParser.lines(response, 'ATI').join('\n');
      if (!RegExp(r'ELM327', caseSensitive: false).hasMatch(identity)) {
        throw ObdFailure(
          'ATI did not identify an ELM327-compatible adapter.',
          reason: ObdFailureReason.elmVerificationFailed,
          rawResponse: response,
        );
      }
      return identity;
    }, generation);
    elmVerified = true;
    for (final command in ['ATS1', 'ATM0', ..._config.setupCommands]) {
      await _ack(command, ObdStage.adapterInitialization, generation);
    }
    // The ELM firmware generates the wake-up pulse and StartCommunication.
    // Never emulate its K-line timing with a host-side Bluetooth delay.
    final support = await _parsed(
      '0100',
      ObdStage.ecuDiscovery,
      (response) {
        final payload = _payload(response, '0100');
        ObdParser.pid(payload, 0, 4);
        return payload;
      },
      generation,
      timeout: _config.discoveryTimeout,
    );
    ecuVerified = ecuEvidenceObserved = true;
    rpmSupport = ObdParser.supported(support, 0, 0x0c)
        ? PidSupport.supported
        : PidSupport.unsupported;
    speedSupport = ObdParser.supported(support, 0, 0x0d)
        ? PidSupport.supported
        : PidSupport.unsupported;
    await _parsed('ATDPN', ObdStage.protocolIdentification, (response) {
      ObdParser.checkErrors(response, command: 'ATDPN');
      final number = ObdParser.lines(response, 'ATDPN').join().trim();
      if (!RegExp('^A?${_config.protocol}\$').hasMatch(number)) {
        throw ObdFailure(
          'Protocol mismatch after selecting ${_config.label}: $number.',
          reason: ObdFailureReason.protocolUnsupported,
          rawResponse: response,
        );
      }
      vehicleProtocol = number;
    }, generation);
    try {
      await _ack('ATAL', ObdStage.adapterInitialization, generation);
      _legacyDtcAvailable = true;
    } on ObdFailure catch (error) {
      if (!channel.valid) rethrow;
      dtcLimitation =
          'Mode 03 unavailable: adapter rejected long replies. $error';
    }
    if (!ObdParser.supported(support, 0, 0x20)) {
      fuelSupport = PidSupport.unsupported;
    } else {
      try {
        fuelSupport = await _parsed(
          '0120',
          ObdStage.capabilityDiscovery,
          (response) =>
              ObdParser.supported(_payload(response, '0120'), 0x20, 0x2f)
              ? PidSupport.supported
              : PidSupport.unsupported,
          generation,
        );
      } on ObdFailure catch (error) {
        fuelSupportError = error;
        fuelSupport = PidSupport.unknown;
        if (!channel.valid) rethrow;
      }
    }
    await refreshMetadata();
  }

  /// Returns the decoded physical value for an implemented Mode 01 PID.
  double decodePid(String response, int pid) {
    final command = '01${pid.toRadixString(16).padLeft(2, '0').toUpperCase()}';
    final payload = _generic ? response : _payload(response, command);
    return switch (pid) {
      0x0c => ObdParser.rpm(payload),
      0x0d => ObdParser.speed(payload),
      0x2f => ObdParser.fuel(payload),
      _ => throw ArgumentError.value(pid, 'pid', 'Supported PIDs: 0C, 0D, 2F'),
    };
  }

  @override
  Future<ObdReading> readRpm() => _readPid(0x0c, 'rpm', rpmSupport);

  @override
  Future<ObdReading> readSpeed() => _readPid(0x0d, 'km/h', speedSupport);

  @override
  Future<ObdReading> readFuel() => _readPid(0x2f, '%', fuelSupport);

  Future<ObdReading> _readPid(int pid, String unit, PidSupport support) async {
    // Do not queue old capability decisions behind a profile reset.
    if (_state != ECUConnectionState.connected) {
      return ObdReading(
        null,
        unit,
        DateTime.now(),
        error: 'Initialize the selected ECU profile before reading.',
        failure: const ObdFailure(
          'Initialize the selected ECU profile before reading.',
          reason: ObdFailureReason.ecuDiscoveryFailed,
          stage: ObdStage.liveData,
        ),
      );
    }
    if (support == PidSupport.unsupported) {
      return ObdReading(null, unit, DateTime.now(), unsupported: true);
    }
    if (support == PidSupport.unknown) {
      return ObdReading(
        null,
        unit,
        DateTime.now(),
        supportUnknown: true,
        error: pid == 0x2f ? fuelSupportError?.toString() : null,
        failure: pid == 0x2f ? fuelSupportError : null,
      );
    }
    final generation = _generation;
    try {
      final value = await _serialize(() async {
        _requireConnected();
        final command =
            '01${pid.toRadixString(16).padLeft(2, '0').toUpperCase()}';
        return _parsed(
          command,
          ObdStage.liveData,
          (response) => decodePid(response, pid),
          generation,
        );
      });
      _checkAttempt(generation);
      ecuVerified = ecuEvidenceObserved = true;
      return ObdReading(value, unit, DateTime.now());
    } catch (error) {
      final failure = _typed(error);
      if (generation == _generation && !_disposed) _recordReadFailure(failure);
      return ObdReading(
        null,
        unit,
        DateTime.now(),
        error: failure.toString(),
        failure: failure,
      );
    }
  }

  @override
  Future<List<String>> retrieveDtcs() async {
    _requireConnected();
    final generation = _generation;
    try {
      return await _serialize(() async {
        _requireConnected();
        if (!dtcAvailable) {
          throw ObdFailure(
            dtcLimitation ?? 'DTC reading is unavailable.',
            reason: ObdFailureReason.protocolUnsupported,
            stage: ObdStage.dtcRead,
            command: '03',
          );
        }
        final codes = await _parsed(
          '03',
          ObdStage.dtcRead,
          (response) => ObdParser.dtcs(
            _generic ? response : _payload(response, '03'),
            can: can,
          ),
          generation,
        );
        ecuVerified = ecuEvidenceObserved = true;
        return codes;
      });
    } catch (error) {
      if (!_disposed && generation == _generation) {
        _recordReadFailure(_typed(error));
      }
      rethrow;
    }
  }

  void _requireConnected() {
    if (_state != ECUConnectionState.connected) {
      throw const ObdFailure(
        'Initialize the selected ECU profile before reading.',
        reason: ObdFailureReason.ecuDiscoveryFailed,
      );
    }
  }

  @override
  Future<void> clearDtcs() async {
    _requireConnected();
    if (!canClearDtcs) {
      throw UnsupportedError(
        'DTC clearing is unavailable for this ECU profile.',
      );
    }
    final generation = _generation;
    await _serialize(() async {
      _checkAttempt(generation);
      _requireConnected();
      await _parsed(
        '04',
        ObdStage.dtcClear,
        (response) => ObdParser.dtcClearAcknowledgement(
          _generic ? response : _payload(response, '04'),
        ),
        generation,
      );
    });
  }

  void startKeepAliveLoop() {
    if (_disposed ||
        _state != ECUConnectionState.connected ||
        !_config.usesTesterPresent) {
      return;
    }
    if (_keepAliveEnabled) return;
    _keepAliveEnabled = true;
    _resetKeepAliveTimer();
  }

  void _noteBusActivity() {
    _keepAliveDue = false;
    if (_keepAliveEnabled) _resetKeepAliveTimer();
  }

  void _resetKeepAliveTimer() {
    _keepAlive?.cancel();
    _keepAlive = Timer.periodic(
      _config.keepAliveInterval,
      (_) => _sendKeepAliveIfIdle(),
    );
  }

  void _sendKeepAliveIfIdle() {
    if (!_keepAliveEnabled ||
        _disposed ||
        _state != ECUConnectionState.connected ||
        !channel.valid) {
      return;
    }
    if (_operations != 0) {
      _keepAliveDue = true;
      return;
    }
    _keepAliveDue = false;
    final generation = _generation;
    unawaited(
      _serialize(() async {
        if (!_keepAliveEnabled || generation != _generation || _disposed) {
          return;
        }
        try {
          await _parsed(
            '3E00',
            ObdStage.diagnostics,
            (response) {
              final payloads = ObdParser.payloads(
                _payload(response, '3E00'),
                '3E00',
              );
              if (payloads.any(
                (data) => data.length != 2 || data[0] != 0x7e || data[1] != 0,
              )) {
                throw ObdFailure(
                  'ECU did not acknowledge Tester Present for ${_config.label}.',
                  reason: ObdFailureReason.ecuRejected,
                  rawResponse: response,
                );
              }
            },
            generation,
            timeout: _config.keepAliveInterval,
          );
        } catch (error) {
          if (!_disposed && generation == _generation) {
            _failSession(_typed(error), notify: true);
          }
        }
      }),
    );
  }

  void stopKeepAliveLoop() {
    _keepAliveEnabled = false;
    _keepAliveDue = false;
    _keepAlive?.cancel();
    _keepAlive = null;
  }

  ObdFailure _typed(Object error) => error is ObdFailure
      ? error
      : ObdFailure(
          error.toString(),
          reason: ObdFailureReason.malformedResponse,
        );

  void _recordReadFailure(ObdFailure failure) {
    if (!channel.valid || !channel.transport.connected) {
      _failSession(failure);
    } else {
      // A complete failed read retains synchronization. Keep maintenance alive
      // and allow a later read to recover current ECU communication evidence.
      ecuVerified = false;
      lastFailure = failure;
    }
  }

  void _failSession(ObdFailure failure, {bool notify = false}) {
    if (_disposed) return;
    final first = _state != ECUConnectionState.error;
    stopKeepAliveLoop();
    ecuVerified = false;
    _state = ECUConnectionState.error;
    lastFailure ??= failure;
    if (notify && first) onFailure?.call(failure);
  }

  /// Cancels outstanding work. A cancelled stream/channel must be replaced.
  void cancel() {
    ++_generation;
    stopKeepAliveLoop();
    channel.cancel();
    ecuVerified = false;
    _state = ECUConnectionState.disconnected;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    ++_generation;
    stopKeepAliveLoop();
    ecuVerified = false;
    _state = ECUConnectionState.disconnected;
    channel.cancel();
    await _connection.cancel();
    if (_ownsChannel) {
      try {
        await channel.dispose();
      } finally {
        await channel.transport.dispose();
      }
    }
  }
}

/// Adapts an already-open raw Bluetooth stream without owning/closing its sink.
class _StreamScannerTransport implements ScannerTransport {
  _StreamScannerTransport(Stream<List<int>> input, this.output) {
    _input = input
        .map(Uint8List.fromList)
        .transform(
          StreamTransformer<Uint8List, Uint8List>.fromHandlers(
            handleError:
                (Object error, StackTrace stack, EventSink<Uint8List> sink) {
                  _lost();
                  sink.addError(error, stack);
                },
            handleDone: (sink) {
              _lost();
              sink.close();
            },
          ),
        )
        .asBroadcastStream(onCancel: (subscription) => subscription.cancel());
  }

  final Sink<List<int>> output;
  late final Stream<Uint8List> _input;
  final _states = StreamController<bool>.broadcast();
  bool _disposed = false;
  @override
  bool connected = true;
  @override
  Stream<Uint8List> get input => _input;
  @override
  Stream<bool> get connectionChanges => _states.stream;
  void _lost() {
    if (_disposed || !connected) return;
    connected = false;
    _states.add(false);
  }

  @override
  Future<void> write(Uint8List bytes) async {
    if (_disposed || !connected) throw StateError('Bluetooth stream closed');
    output.add(bytes);
  }

  @override
  Future<void> disconnect() async => _lost();
  @override
  Future<void> connect(ScannerDevice device) async =>
      throw UnsupportedError('Supply a new connected Bluetooth stream');
  @override
  Future<List<ScannerDevice>> scan() async =>
      throw UnsupportedError('Scan using the Bluetooth transport');
  @override
  Future<void> openSettings() async =>
      throw UnsupportedError('Open settings using the Bluetooth transport');
  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _lost();
    _disposed = true;
    await _states.close();
  }
}
