import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../bluetooth/transport.dart';
import '../models/obd_vehicle_profile.dart';
import '../models/vehicle_protocol_catalog.dart';
import '../models/vehicle_protocol_option.dart';
import '../obd/command_record.dart';
import '../obd/ecu_connection_diagnostics.dart';
import '../obd/elm_channel.dart';
import '../obd/obd_failure.dart';
import '../obd/obd_session.dart';
import '../obd/dtc_scan.dart';
import '../services/obd/kwp2000_ecu_service.dart';
import '../services/obd/proton_ems700_session.dart';

class DebugController extends ChangeNotifier {
  DebugController(
    this.transport, {
    this.commandTimeout = const Duration(seconds: 8),
    this.diagnosticsBudget = const Duration(seconds: 60),
    this.automaticDiscoveryTimeout = const Duration(seconds: 30),
    this.trialTimeout = const Duration(seconds: 15),
  }) {
    _connection = transport.connectionChanges.listen((connected) {
      if (!connected && bluetoothConnected && !_disposed) {
        error =
            'Bluetooth connection lost. Check power/range, then tap Reconnect.';
        _log(error!);
        final generation = _generation;
        // Let the channel classify an in-flight transport loss before disposal;
        // otherwise a dropped socket is incorrectly recorded as user Cancel.
        unawaited(
          Future<void>.delayed(Duration.zero, () async {
            if (!_disposed &&
                generation == _generation &&
                bluetoothConnected &&
                !transport.connected) {
              await disconnect(preserveError: true);
            }
          }),
        );
      }
    });
  }

  final ScannerTransport transport;
  final Duration commandTimeout;
  final Duration diagnosticsBudget;
  final Duration automaticDiscoveryTimeout;
  final Duration trialTimeout;
  late final StreamSubscription<bool> _connection;
  ElmChannel? _channel;
  ObdSession? _session;
  Future<void>? _pendingConnect;
  Timer? _timer;
  bool _disposed = false;
  int _generation = 0;
  int? _retiringGeneration;
  bool busy = false;
  bool scanning = false;
  bool diagnosing = false;
  bool ready = false;
  bool bluetoothConnected = false;
  bool _elmVerified = false;
  bool _ecuVerified = false;
  bool _ecuEvidenceObserved = false;
  bool kwpTrialAttempted = false;
  String state = 'Disconnected';
  String? error;
  String? copyError;
  ObdFailure? lastFailure;
  ScannerDevice? selected;
  OBDProfileConfig selectedProfile = OBDProfileConfig.genericAuto;
  VehicleProtocolOption? selectedProtocolOption =
      VehicleProtocolCatalog.defaultOption;
  OBDProfileConfig? attemptProfile;
  List<ScannerDevice> devices = [];
  final List<String> logs = [];
  final List<CommandRecord> records = [];
  ObdReading? rpm;
  ObdReading? speed;
  ObdReading? fuel;
  final Map<int, ObdReading> ems700Readings = {};
  List<String>? dtcs;
  DtcScan? dtcScan;
  String? dtcError;
  DateTime? dtcTime;
  String _protocol = '—';
  String? adapterVoltage;
  String? protocolDescription;
  final Map<String, ObdFailure> metadataErrors = {};
  String? fuelSupportError;
  bool dtcAvailable = false;
  String? dtcLimitation;

  /// These flags are evidence from the latest connection attempt. The UI must
  /// label them as historical when [bluetoothConnected] is false.
  bool get elmVerified => _elmVerified;
  bool get ecuVerified =>
      bluetoothConnected ? _ecuVerified : _ecuEvidenceObserved;
  bool get ecuEvidenceObserved => _ecuEvidenceObserved;
  String get protocol => _protocol;
  bool get canConnectProfile => selectedProtocolOption?.supported ?? true;
  bool get isEms700 =>
      canConnectProfile &&
      selectedProfile.profile == VehicleProfile.protonEms700CarScanner;
  bool get isExplicitObdProtocolAttempt =>
      selectedProtocolOption?.isObdProtocol == true &&
      selectedProtocolOption?.elmProtocolNumber != null;
  String get selectedConnectionLabel => isExplicitObdProtocolAttempt
      ? selectedProtocolOption!.name
      : selectedProfile.label;
  String get attemptConnectionLabel => isExplicitObdProtocolAttempt
      ? selectedConnectionLabel
      : attemptProfile?.label ?? selectedConnectionLabel;
  bool get canRunDiagnostics =>
      selected != null && !busy && !ready && canConnectProfile;
  bool get canSelectProfile =>
      !_disposed && !busy && !bluetoothConnected && !ready;

  Future<void> selectProfile(OBDProfileConfig profile) async {
    if (!canSelectProfile) return;
    profile.validate();
    if (selectedProfile.profile == profile.profile) return;
    // Legacy programmatic presets remain available to existing callers, but
    // are not mislabeled as an APK catalog profile with a different handshake.
    selectedProtocolOption = null;
    selectedProfile = profile;
    _notify();
    final device = selected;
    if (device != null) await connect(device);
  }

  Future<void> selectProtocolOption(
    VehicleProtocolOption option, {
    bool reconnect = true,
  }) async {
    if (!canSelectProfile || selectedProtocolOption?.id == option.id) return;
    if (!VehicleProtocolCatalog.allOptions.contains(option)) {
      throw ArgumentError(
        'Select an entry from the reviewed protocol catalog.',
      );
    }
    selectedProtocolOption = option;
    error = null;
    final config = option.connectionConfig;
    if (config != null) selectedProfile = config;
    _notify();
    final device = selected;
    if (reconnect && config != null && device != null) await connect(device);
  }

  String get transcript => [
    'CarCare OBD diagnostic transcript',
    'Scanner: ${selected?.name ?? 'not selected'} (${selected?.address ?? '—'})',
    'Connection: $state',
    'Selected profile: $selectedConnectionLabel (${selectedProfile.profile.name})',
    if (selectedProtocolOption != null)
      'Vehicle profile: ${selectedProtocolOption!.brand} / '
          '${selectedProtocolOption!.name} (${selectedProtocolOption!.id}); '
          '${selectedProtocolOption!.availability}',
    if (attemptProfile != null)
      'Attempt profile: $attemptConnectionLabel '
          '(${attemptProfile!.profile.name})',
    'Evidence: Bluetooth ${bluetoothConnected ? 'connected' : 'disconnected'}; '
        'ELM $_elmVerified; ECU currently $_ecuVerified; '
        'matching ECU reply observed $_ecuEvidenceObserved; protocol $_protocol',
    if (lastFailure != null) 'Latest failure: $lastFailure',
    'Commands (oldest first; latest ${records.length} retained):',
    ...records.map((record) => record.format()),
    'Events (oldest first; latest ${logs.length} retained):',
    ...logs.reversed,
  ].join('\n');

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _log(String text) {
    if (_disposed) return;
    final concise = text.length > 180 ? '${text.substring(0, 180)}…' : text;
    logs.insert(0, '${DateTime.now().toIso8601String()} $concise');
    if (logs.length > 80) logs.removeLast();
    _notify();
  }

  void _record(CommandRecord record, int generation) {
    if (_disposed ||
        (generation != _generation && generation != _retiringGeneration)) {
      return;
    }
    records.add(record);
    if (records.length > 80) records.removeAt(0);
    if (record.command == 'ATTP5' &&
        attemptProfile?.profile == VehicleProfile.genericAuto &&
        !isExplicitObdProtocolAttempt) {
      kwpTrialAttempted = true;
    }
    _syncEvidence();
    _notify();
  }

  void _syncEvidence() {
    final session = _session;
    if (session == null) return;
    if (session is ProtonEms700Session) {
      ems700Readings
        ..clear()
        ..addAll(session.sensorReadings);
    }
    _elmVerified = session.elmVerified;
    _ecuVerified = session.ecuVerified;
    _ecuEvidenceObserved = session.ecuEvidenceObserved;
    if (session.vehicleProtocol.isNotEmpty) _protocol = session.vehicleProtocol;
    adapterVoltage = session.adapterVoltage;
    protocolDescription = session.protocolDescription;
    metadataErrors
      ..clear()
      ..addAll(session.metadataErrors);
    fuelSupportError = session.fuelSupportError?.toString();
    dtcAvailable = session.dtcAvailable;
    dtcLimitation = session.dtcLimitation;
  }

  Future<void> scan() async {
    if (busy || bluetoothConnected || _disposed) return;
    final generation = ++_generation;
    busy = scanning = true;
    error = null;
    _log('Scanning Classic devices for 8 seconds (including paired devices).');
    try {
      final found = await transport.scan();
      if (_disposed || generation != _generation) return;
      devices = found;
      if (devices.isEmpty) {
        error = 'No devices found. Check scanner power, enable Bluetooth, pair in Android Settings, then scan again.';
      }
      _log('Found ${devices.length} device(s).');
    } catch (e) {
      if (_disposed || generation != _generation) return;
      error = e.toString();
      _log(error!);
    } finally {
      if (!_disposed && generation == _generation) {
        busy = scanning = false;
        _notify();
      }
    }
  }

  Future<void> connect(ScannerDevice device) =>
      _connect(device, runDiagnostics: false);

  /// A diagnostic retry always gets a fresh socket and channel. This also
  /// isolates any late bytes from the previous attempt.
  Future<void> runEcuDiagnostics() async {
    final device = selected;
    if (device == null || !canRunDiagnostics || _disposed) return;
    await _connect(device, runDiagnostics: true);
  }

  Future<void> _connect(
    ScannerDevice device, {
    required bool runDiagnostics,
  }) async {
    if (busy || _disposed) return;
    if (!canConnectProfile) {
      error = selectedProtocolOption!.availability;
      _notify();
      return;
    }
    final profile = selectedProfile;
    final generation = ++_generation;
    busy = true;
    diagnosing = runDiagnostics;
    selected = device;
    attemptProfile = profile;
    records.clear();
    logs.clear();
    state = 'Connecting';
    ready = false;
    error = null;
    lastFailure = null;
    _elmVerified = _ecuVerified = _ecuEvidenceObserved = false;
    kwpTrialAttempted = false;
    _protocol = '—';
    adapterVoltage = protocolDescription = null;
    metadataErrors.clear();
    fuelSupportError = dtcLimitation = null;
    dtcAvailable = false;
    rpm = speed = fuel = null;
    ems700Readings.clear();
    dtcs = null;
    dtcError = null;
    dtcTime = null;
    _log(
      'Connecting to ${device.name}; $selectedConnectionLabel; fresh RFCOMM SPP session.',
    );
    try {
      await _closeResources();
      if (_disposed || generation != _generation) return;
      await _connectTransport(device, generation);
      if (_disposed || generation != _generation) return;
      bluetoothConnected = true;
      state = runDiagnostics
          ? 'Bluetooth connected • running ECU diagnostics'
          : 'Bluetooth connected • initializing ELM / ECU';
      _log('RFCOMM SPP connection established.');
      final channel = ElmChannel(
        transport,
        timeout: commandTimeout,
        allowedCommands: profile.allowedCommands,
        log: (text) {
          if (!_disposed && generation == _generation) _log(text);
        },
        onRecord: (record) => _record(record, generation),
      );
      _channel = channel;
      void sessionFailure(Object failure) {
        if (_disposed || generation != _generation || !ready) return;
        _timer?.cancel();
        _syncEvidence();
        ready = false;
        rpm = speed = fuel = null;
        ems700Readings.clear();
        error = failure.toString();
        if (failure is ObdFailure) lastFailure = failure;
        state = '${profile.label} communication failed';
        _log(error!);
        if (!channel.valid) unawaited(disconnect(preserveError: true));
      }

      final explicitProtocol = selectedProtocolOption?.elmProtocolNumber;
      final standardProtocolAttempt =
          isExplicitObdProtocolAttempt && explicitProtocol != 4;
      final ObdSession session = standardProtocolAttempt
          ? ObdSession(channel)
          : profile.profile == VehicleProfile.genericAuto
          ? ObdSession(channel)
          : profile.profile == VehicleProfile.protonEms700CarScanner
          ? ProtonEms700Session(
              channel,
              keepAliveInterval: profile.keepAliveInterval,
              onFailure: sessionFailure,
              log: (text) {
                if (!_disposed && generation == _generation) _log(text);
              },
            )
          : KWP2000ECUService.fromChannel(
              channel,
              config: profile,
              onFailure: (failure) {
                if (_disposed || generation != _generation || !ready) return;
                _timer?.cancel();
                _syncEvidence();
                ready = false;
                rpm = speed = fuel = null;
                error = failure.toString();
                if (failure is ObdFailure) lastFailure = failure;
                state = '${profile.label} communication failed';
                _log(error!);
                if (!channel.valid) {
                  unawaited(disconnect(preserveError: true));
                }
              },
            );
      _session = session;
      if (runDiagnostics &&
          profile.profile == VehicleProfile.genericAuto &&
          !isExplicitObdProtocolAttempt) {
        _log(
          'Diagnostics: automatic discovery, then at most one experimental '
          'KWP fast-init trial; ${diagnosticsBudget.inSeconds}s total budget. '
          'This is not a verified Proton enhanced profile.',
        );
        await EcuConnectionDiagnostics(
          channel,
          session,
          overallBudget: diagnosticsBudget,
          automaticTimeout: automaticDiscoveryTimeout,
          trialTimeout: trialTimeout,
        ).run();
      } else if (standardProtocolAttempt) {
        _log(
          'Attempting ELM OBD protocol $explicitProtocol'
          '${explicitProtocol == 0 ? ' with automatic search' : ''}.',
        );
        await session.initializeWithProtocol(explicitProtocol!);
      } else if (runDiagnostics) {
        _log(
          'Diagnostics: one ${profile.label} handshake; '
          '${diagnosticsBudget.inSeconds}s total budget.',
        );
        await session.initialize().timeout(
          diagnosticsBudget,
          onTimeout: () {
            channel.cancel();
            session.ecuVerified = false;
            throw ObdFailure(
              '${profile.label} diagnostics reached the total time limit. Reconnect to retry.',
              reason: ObdFailureReason.budgetExceeded,
              stage: ObdStage.diagnostics,
            );
          },
        );
      } else {
        await session.initialize();
      }
      if (_disposed || generation != _generation) return;
      _syncEvidence();
      if (!channel.valid || !transport.connected || !session.ecuVerified) {
        throw const ObdFailure(
          'ECU connection ended before initialization completed. Reconnect.',
          reason: ObdFailureReason.transportLost,
          stage: ObdStage.ecuDiscovery,
        );
      }
      ready = true;
      state = kwpTrialAttempted
          ? 'Connected • polling • KWP fast-init trial verified'
          : 'Connected • polling • $selectedConnectionLabel';
      _log(
        isEms700
            ? 'Matching EMS700 6210AD response verified; protocol ${session.vehicleProtocol}.'
            : 'Matching ECU Mode 01 response verified; protocol ${session.vehicleProtocol}.',
      );
    } catch (e) {
      if (generation != _generation || _disposed) return;
      _syncEvidence();
      if (e is ObdFailure) lastFailure = e;
      error = e.toString();
      _log(error!);
      if (_channel?.valid == true && transport.connected && elmVerified) {
        // A prompt-complete ECU error does not imply Bluetooth/ELM failure.
        state = lastFailure?.stage == ObdStage.adapterInitialization
            ? 'Bluetooth connected • ELM responding • ELM setup incomplete'
            : ecuVerified
            ? 'Bluetooth connected • ELM responding • ECU initialization incomplete'
            : 'Bluetooth connected • ELM responding • ECU discovery failed';
      } else {
        try {
          await _closeResources();
        } catch (cleanupError) {
          error =
              '$error Disconnect also failed: $cleanupError. '
              'Retry disconnect or restart the app.';
          _log(error!);
        }
        state = 'Disconnected';
      }
    } finally {
      if (generation == _generation && !_disposed) {
        busy = diagnosing = false;
        _notify();
        if (ready) _schedule();
      }
    }
  }

  /// A cancelled native connect may settle after disconnect. Keep its cleanup
  /// within a fence so it cannot close a newer connection still being opened.
  Future<void> _connectTransport(ScannerDevice device, int generation) async {
    final previous = _pendingConnect;
    if (previous != null) {
      await previous.then<void>((_) {}, onError: (Object _) {});
    }
    if (_disposed || generation != _generation) return;
    final pending = () async {
      await transport.connect(device);
      if (_disposed || generation != _generation) {
        await transport.disconnect();
      }
    }();
    _pendingConnect = pending;
    try {
      await pending;
    } finally {
      if (identical(_pendingConnect, pending)) _pendingConnect = null;
    }
  }

  void _schedule() {
    _timer?.cancel();
    if (ready && !_disposed && !_clearingDtcs) {
      _timer = Timer(const Duration(seconds: 1), () => unawaited(poll()));
    }
  }

  Future<void> poll() async {
    final session = _session;
    final generation = _generation;
    if (!ready || busy || _clearingDtcs || session == null || _disposed) return;
    busy = true;
    _timer?.cancel();
    _notify();
    try {
      final nextRpm = await session.readRpm();
      if (generation != _generation || _disposed) return;
      rpm = nextRpm;
      if (_channel?.valid == true) {
        final nextSpeed = await session.readSpeed();
        if (generation != _generation || _disposed) return;
        speed = nextSpeed;
      }
      if (_channel?.valid == true) {
        final nextFuel = await session.readFuel();
        if (generation != _generation || _disposed) return;
        fuel = nextFuel;
      }
      error = rpm?.error ?? speed?.error ?? fuel?.error;
      lastFailure = rpm?.failure ?? speed?.failure ?? fuel?.failure;
      _syncEvidence();
      if (_channel?.valid != true) await disconnect(preserveError: true);
    } catch (e) {
      if (generation != _generation || _disposed) return;
      speed = null;
      error = e.toString();
      if (e is ObdFailure) lastFailure = e;
      _log(error!);
      _syncEvidence();
      if (_channel?.valid != true) await disconnect(preserveError: true);
    } finally {
      if (generation == _generation && !_disposed) {
        busy = false;
        _notify();
        _schedule();
      }
    }
  }

  Future<void> readEms700Sensor(int id) async {
    final session = _session;
    final generation = _generation;
    if (!ready || busy || _disposed || session is! ProtonEms700Session) return;
    busy = true;
    _timer?.cancel();
    _notify();
    try {
      final reading = await session.readSensor(id);
      if (_disposed || generation != _generation) return;
      ems700Readings[id] = reading;
      if (id == 12990003) rpm = reading;
      if (id == 12990012) speed = reading;
      error = reading.error;
      lastFailure = reading.failure;
      _syncEvidence();
      if (_channel?.valid != true) await disconnect(preserveError: true);
    } finally {
      if (!_disposed && generation == _generation) {
        busy = false;
        _notify();
        _schedule();
      }
    }
  }

  Future<void> retrieveDtcs() async {
    final session = _session;
    final generation = _generation;
    if (!ready ||
        busy ||
        _clearingDtcs ||
        !dtcAvailable ||
        session == null ||
        _disposed) {
      return;
    }
    busy = true;
    _timer?.cancel();
    dtcs = null;
    dtcError = null;
    dtcTime = null;
    _notify();
    try {
      final scan = await session.retrieveDtcScan();
      final codes = scan.codes;
      if (generation != _generation || _disposed) return;
      dtcScan = scan;
      dtcs = codes;
      dtcTime = DateTime.now();
      _log(
        '${isEms700 ? 'KWP Mode 18' : 'Mode 03'} completed: ${codes.length} DTC(s).',
      );
      _syncEvidence();
      if (scan.limitations.isNotEmpty) {
        dtcLimitation = [
          ?dtcLimitation,
          ...scan.limitations,
        ].join('\n');
      }
    } catch (e) {
      if (generation != _generation || _disposed) return;
      dtcError = e.toString();
      if (e is ObdFailure) lastFailure = e;
      _log(dtcError!);
      _syncEvidence();
      if (_channel?.valid != true) {
        error = dtcError;
        await disconnect(preserveError: true);
      }
    } finally {
      if (generation == _generation && !_disposed) {
        busy = false;
        _notify();
        _schedule();
      }
    }
  }

  bool _clearingDtcs = false;
  bool get canClearDtcs => _session?.canClearDtcs == true;

  /// Only called by the confirmed service-reset flow. Pause ordinary polling,
  /// send one clear request, then read the ECU again before publishing a scan.
  Future<List<String>> clearDtcs() async {
    if (_clearingDtcs) throw StateError('DTC clearing is already in progress.');
    final generation = _generation;
    _clearingDtcs = true;
    _timer?.cancel();
    var ownsBusy = false;
    var acknowledged = false;
    var requested = false;
    try {
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (busy && DateTime.now().isBefore(deadline)) {
        if (_disposed || generation != _generation) {
          throw StateError(
            'The scanner connection changed. Reconnect and retry.',
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final session = _session;
      if (_disposed || generation != _generation || !ready || session == null) {
        throw StateError(
          'Connect the scanner to this vehicle before clearing DTCs.',
        );
      }
      if (busy) throw StateError('The scanner is busy. Please try again.');
      if (!session.canClearDtcs) {
        throw UnsupportedError(
          'DTC clearing is unavailable for this ECU profile.',
        );
      }
      if ((rpm?.value ?? 0) > 0 || (speed?.value ?? 0) > 0) {
        throw StateError(
          'Stop the vehicle and switch the engine off, with ignition on, before clearing DTCs.',
        );
      }
      busy = ownsBusy = true;
      dtcError = null;
      _notify();
      requested = true;
      await session.clearDtcs();
      acknowledged = true;
      if (_disposed || generation != _generation) {
        throw StateError('The scanner connection changed during clearing.');
      }
      final scan = await session.retrieveDtcScan();
      final remaining = scan.codes;
      if (_disposed || generation != _generation) {
        throw StateError('The scanner connection changed during verification.');
      }
      dtcs = remaining;
      dtcScan = scan;
      dtcTime = DateTime.now();
      _syncEvidence();
      _log(
        'ECU accepted DTC clearing. Rescan returned ${remaining.length} code(s); this does not establish repair.',
      );
      return remaining;
    } catch (failure) {
      if (!_disposed && generation == _generation) {
        dtcError = !requested
            ? failure.toString()
            : acknowledged
            ? 'The ECU accepted clearing, but verification failed: $failure. Rescan before marking the DTC resolved.'
            : 'DTC clearing was not confirmed: $failure. Rescan before retrying; the ECU may have received the request.';
        _log(dtcError!);
        _syncEvidence();
        if (_channel?.valid != true) {
          error = dtcError;
          await disconnect(preserveError: true);
        }
      }
      throw StateError(
        dtcError ?? 'DTC clearing was interrupted. Reconnect and rescan.',
      );
    } finally {
      _clearingDtcs = false;
      if (!_disposed && generation == _generation) {
        if (ownsBusy) busy = false;
        _notify();
        _schedule();
      }
    }
  }

  Future<void> _closeResources() async {
    ready = false;
    bluetoothConnected = false;
    _timer?.cancel();
    final channel = _channel;
    final session = _session;
    _channel = null;
    _session = null;
    try {
      try {
        if (session is KWP2000ECUService) await session.dispose();
        if (session is ProtonEms700Session) await session.dispose();
      } finally {
        await channel?.dispose();
      }
    } finally {
      await transport.disconnect();
    }
  }

  Future<void> disconnect({bool preserveError = false}) async {
    _retiringGeneration = _generation;
    final generation = ++_generation;
    if (diagnosing) {
      _log('ECU diagnostics cancelled; reconnect uses a fresh socket.');
    }
    _syncEvidence();
    ready = false;
    diagnosing = scanning = false;
    state = 'Disconnecting';
    busy = true;
    rpm = speed = fuel = null;
    ems700Readings.clear();
    if (!preserveError) {
      error = null;
      dtcs = null;
      dtcError = null;
      dtcTime = null;
    }
    _notify();
    try {
      await _closeResources();
    } catch (e) {
      if (generation == _generation) {
        error = 'Disconnect error: $e. Retry disconnect or restart the app.';
      }
    }
    if (generation == _generation) {
      state = 'Disconnected';
      busy = false;
      _retiringGeneration = null;
    }
    _notify();
  }

  Future<bool> copyTranscript() async {
    copyError = null;
    try {
      await Clipboard.setData(ClipboardData(text: transcript));
      return true;
    } catch (e) {
      copyError = 'Could not copy transcript: $e. Select and copy it below.';
      _notify();
      return false;
    }
  }

  Future<void> settings() async {
    try {
      await transport.openSettings();
    } catch (e) {
      error = e.toString();
      _notify();
    }
  }

  Future<void> _shutdown() async {
    await _connection.cancel();
    await disconnect();
    await _pendingConnect?.then<void>((_) {}, onError: (Object _) {});
    try {
      await transport.dispose();
    } catch (_) {
      // The widget is gone; listeners and the channel have already been closed.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    unawaited(_shutdown());
    super.dispose();
  }
}
