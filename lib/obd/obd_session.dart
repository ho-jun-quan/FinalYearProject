import 'elm_channel.dart';
import 'dtc_scan.dart';
import 'obd_failure.dart';
import 'obd_parser.dart';

enum PidSupport { supported, unsupported, unknown }

class ObdReading {
  const ObdReading(
    this.value,
    this.unit,
    this.timestamp, {
    this.error,
    this.failure,
    this.unsupported = false,
    this.supportUnknown = false,
  });
  final double? value;
  final String unit;
  final DateTime timestamp;
  final String? error;
  final ObdFailure? failure;
  final bool unsupported;
  final bool supportUnknown;
}

/// Generic OBD with explicit, confirmed DTC clearing. A selected KWP trial
/// still requires a valid standard
/// 41 00 reply; it does not pretend to implement an undocumented Proton mode.
class ObdSession {
  ObdSession(this.channel);
  final ElmChannel channel;
  bool elmVerified = false;
  bool ecuVerified = false;
  // Historical matching-response evidence for this adapter attempt. Current
  // communication can fail later without rewriting what was already observed.
  bool ecuEvidenceObserved = false;
  PidSupport rpmSupport = PidSupport.unknown;
  PidSupport speedSupport = PidSupport.unknown;
  PidSupport fuelSupport = PidSupport.unknown;
  bool get rpmSupported => rpmSupport == PidSupport.supported;
  bool get speedSupported => speedSupport == PidSupport.supported;
  bool get fuelSupported => fuelSupport == PidSupport.supported;
  ObdFailure? fuelSupportError;
  bool can = false;
  String identity = '';
  String vehicleProtocol = '';
  String? adapterVoltage;
  String? protocolDescription;
  final metadataErrors = <String, ObdFailure>{};
  bool _adapterInitialized = false;
  bool _dtcAvailable = false;
  bool get dtcAvailable => _dtcAvailable;
  String? dtcLimitation;

  Future<DtcScan> retrieveDtcScan() async {
    final confirmed = await retrieveDtcs();
    final statuses = <String, Set<DtcStatus>>{
      for (final code in confirmed) code: {DtcStatus.confirmed},
    };
    final scopes = <DtcStatus>{DtcStatus.confirmed};
    final limitations = <String>[];
    for (final entry in {
      '07': DtcStatus.pending,
      '0A': DtcStatus.permanent,
    }.entries) {
      if (!channel.valid || !channel.allowedCommands.contains(entry.key)) {
        limitations.add(
          '${entry.value.name} status unavailable for this scanner/profile.',
        );
        continue;
      }
      try {
        final codes = await _parseCommand(
          entry.key,
          ObdStage.dtcRead,
          (reply) => ObdParser.dtcs(reply, can: can, mode: entry.key),
        );
        scopes.add(entry.value);
        for (final code in codes) {
          statuses.putIfAbsent(code, () => <DtcStatus>{}).add(entry.value);
        }
      } catch (error) {
        limitations.add('${entry.value.name} status unavailable: $error');
      }
    }
    return DtcScan(
      statuses: statuses,
      successfulScopes: scopes,
      limitations: limitations,
    );
  }

  ObdFailure? _cafFailure;
  ObdFailure? _longFailure;

  Future<T> _parseCommand<T>(
    String command,
    ObdStage stage,
    T Function(String) parse, {
    Duration? timeout,
  }) async {
    try {
      return parse(
        await channel.command(command, stage: stage, timeout: timeout),
      );
    } catch (e) {
      throw channel.contextualize(e, command, stage);
    }
  }

  Future<void> _acknowledge(
    String command,
    ObdStage stage,
  ) => _parseCommand(command, stage, (response) {
    ObdParser.checkErrors(response, command: command);
    if (!ObdParser.lines(response, command).contains('OK')) {
      throw ObdFailure(
        'ELM initialization failed: $command was not acknowledged. Confirm ELM compatibility; no persistent-setting fallback is used.',
        reason: ObdFailureReason.commandRejected,
        rawResponse: response,
      );
    }
  });

  Future<ObdFailure?> _optionalAcknowledge(String command) async {
    try {
      await _acknowledge(command, ObdStage.adapterInitialization);
      return null;
    } on ObdFailure catch (e) {
      if (!channel.valid) rethrow;
      return e;
    }
  }

  Future<void> initialize() async {
    await initializeAdapter();
    try {
      await discoverEcu();
    } catch (_) {
      // Preserve the original discovery evidence even if optional metadata
      // times out. The invalid channel still tells the caller to reconnect.
      if (channel.valid) {
        try {
          await refreshMetadata();
        } on ObdFailure {
          // refreshMetadata records its own limitation before throwing.
        }
      }
      rethrow;
    }
    await refreshMetadata();
  }

  /// Initialize the standard read-only session using one explicit ELM protocol
  /// attempt. Protocol 0 asks the adapter to search automatically.
  Future<void> initializeWithProtocol(int protocol) async {
    if (protocol < 0 || protocol > 9) {
      throw const ObdFailure(
        'Only ELM standard OBD protocol numbers 0 through 9 are available.',
        reason: ObdFailureReason.protocolUnsupported,
      );
    }
    await initializeAdapter();
    try {
      await discoverEcu(protocol: protocol);
    } catch (_) {
      if (channel.valid) {
        try {
          await refreshMetadata();
        } on ObdFailure {
          // Preserve the first protocol-attempt failure.
        }
      }
      rethrow;
    }
    await refreshMetadata();
  }

  Future<void> initializeAdapter() async {
    _adapterInitialized = false;
    elmVerified = ecuVerified = false;
    ecuEvidenceObserved = false;
    rpmSupport = speedSupport = fuelSupport = PidSupport.unknown;
    fuelSupportError = null;
    _dtcAvailable = false;
    dtcLimitation = null;
    _cafFailure = _longFailure = null;
    identity = vehicleProtocol = '';
    can = false;
    adapterVoltage = protocolDescription = null;
    metadataErrors.clear();
    await _parseCommand('ATZ', ObdStage.adapterInitialization, (response) {
      ObdParser.checkErrors(response, command: 'ATZ');
    });
    identity = await _parseCommand('ATI', ObdStage.adapterInitialization, (
      response,
    ) {
      ObdParser.checkErrors(response, command: 'ATI');
      final value = ObdParser.lines(response, 'ATI').join('\n');
      if (!RegExp(r'ELM327', caseSensitive: false).hasMatch(value)) {
        throw ObdFailure(
          'ELM327 verification failed: ATI did not report an ELM327-compatible interface. Confirm scanner protocol/firmware.',
          reason: ObdFailureReason.elmVerificationFailed,
          rawResponse: response,
        );
      }
      return value;
    });
    elmVerified = true;
    for (final command in ['ATE0', 'ATL0', 'ATS1', 'ATH0', 'ATM0']) {
      await _acknowledge(command, ObdStage.adapterInitialization);
    }
    // The protocol is not yet known. A rejected CAF command is fatal only for
    // CAN; rejected long messages disable DTCs without removing live PIDs.
    _cafFailure = await _optionalAcknowledge('ATCAF1');
    _longFailure = await _optionalAcknowledge('ATAL');
    if (_longFailure != null) {
      dtcLimitation =
          'Mode 03 unavailable: the adapter rejected ATAL, so complete long DTC replies cannot be guaranteed. ${_longFailure!.message}';
    }
    _adapterInitialized = true;
  }

  Future<void> discoverEcu({int protocol = 0, Duration? timeout}) async {
    if (!_adapterInitialized || !channel.valid) {
      throw const ObdFailure(
        'Initialize a fresh ELM channel before ECU discovery.',
        reason: ObdFailureReason.transportLost,
        stage: ObdStage.ecuDiscovery,
      );
    }
    if (protocol < 0 || protocol > 9) {
      throw const ObdFailure(
        'Only ELM standard OBD protocol numbers 0 through 9 are available.',
        reason: ObdFailureReason.protocolUnsupported,
        stage: ObdStage.ecuDiscovery,
      );
    }
    // Verification belongs to this probe. A failed distinct trial cannot keep
    // a stale successful status from an earlier profile.
    ecuVerified = false;
    rpmSupport = speedSupport = fuelSupport = PidSupport.unknown;
    fuelSupportError = null;
    _dtcAvailable = false;
    vehicleProtocol = '';
    protocolDescription = null;
    can = false;
    if (protocol == 5) {
      await _acknowledge('ATPC', ObdStage.ecuDiscovery);
    }
    await _acknowledge('ATTP$protocol', ObdStage.ecuDiscovery);
    final support = await _parseCommand('0100', ObdStage.ecuDiscovery, (
      response,
    ) {
      ObdParser.pid(response, 0, 4);
      return response;
    }, timeout: timeout ?? Duration(seconds: protocol == 0 ? 30 : 15));
    ecuVerified = true;
    ecuEvidenceObserved = true;
    final number = await _parseCommand('ATDPN', ObdStage.protocolIdentification, (
      response,
    ) {
      ObdParser.checkErrors(response, command: 'ATDPN');
      vehicleProtocol = ObdParser.lines(response, 'ATDPN').join().trim();
      if (!RegExp(r'^A?[1-9]$').hasMatch(vehicleProtocol)) {
        throw ObdFailure(
          'Unknown/unsupported vehicle protocol from ATDPN. Only standard OBD protocols 1–9 are supported.',
          reason: ObdFailureReason.protocolUnsupported,
          rawResponse: response,
        );
      }
      final number = int.parse(vehicleProtocol.replaceFirst(RegExp(r'^A'), ''));
      if (protocol != 0 && number != protocol) {
        throw ObdFailure(
          'Protocol mismatch: ATDPN reported $vehicleProtocol after selecting protocol $protocol. Reconnect and check adapter firmware.',
          reason: ObdFailureReason.protocolUnsupported,
          rawResponse: response,
        );
      }
      return number;
    });
    can = number >= 6;
    if (can && _cafFailure != null) {
      throw ObdFailure(
        'ELM CAN autoformatting initialization failed at ATCAF1. This app cannot safely parse header-free CAN replies from this firmware.',
        reason: ObdFailureReason.protocolUnsupported,
        stage: ObdStage.protocolIdentification,
        command: 'ATCAF1',
        rawResponse: _cafFailure!.rawResponse,
        elapsed: _cafFailure!.elapsed,
      );
    }
    rpmSupport = ObdParser.supported(support, 0, 0x0c)
        ? PidSupport.supported
        : PidSupport.unsupported;
    speedSupport = ObdParser.supported(support, 0, 0x0d)
        ? PidSupport.supported
        : PidSupport.unsupported;
    if (!ObdParser.supported(support, 0, 0x20)) {
      fuelSupport = PidSupport.unsupported;
    } else {
      try {
        fuelSupport = await _parseCommand(
          '0120',
          ObdStage.capabilityDiscovery,
          (response) => ObdParser.supported(response, 0x20, 0x2f)
              ? PidSupport.supported
              : PidSupport.unsupported,
        );
      } on ObdFailure catch (e) {
        fuelSupportError = e;
        fuelSupport = PidSupport.unknown;
        if (!channel.valid) {
          ecuVerified = false;
          rethrow;
        }
        // A complete failed optional bitmap must not erase verified RPM or
        // invent a negative capability bit that the ECU did not return.
      }
    }
    _dtcAvailable = _longFailure == null;
  }

  /// Optional information only. Rejected/malformed complete replies are
  /// limitations; a host timeout still poisons the channel and is propagated.
  Future<void> refreshMetadata() async {
    if (!channel.valid || !channel.transport.connected) return;
    for (final command in ['ATRV', 'ATDP']) {
      if (!channel.valid) return;
      try {
        final value = await _parseCommand(command, ObdStage.diagnostics, (
          response,
        ) {
          ObdParser.checkErrors(response, command: command);
          final value = ObdParser.lines(response, command).join(' ').trim();
          if (value.isEmpty ||
              value == 'OK' ||
              command == 'ATRV' &&
                  !RegExp(r'^\d+(?:\.\d+)?\s*V$').hasMatch(value)) {
            throw ObdFailure(
              'Optional $command metadata was not recognized; voltage/protocol details remain unknown.',
              reason: ObdFailureReason.malformedResponse,
              rawResponse: response,
            );
          }
          return value;
        });
        metadataErrors.remove(command);
        if (command == 'ATRV') {
          adapterVoltage = value;
        } else {
          protocolDescription = value;
        }
      } on ObdFailure catch (e) {
        metadataErrors[command] = e;
        if (!channel.valid) {
          ecuVerified = false;
          rethrow;
        }
      }
    }
  }

  Future<ObdReading> readRpm() =>
      _read('010C', 'rpm', rpmSupport, ObdParser.rpm);
  Future<ObdReading> readSpeed() =>
      _read('010D', 'km/h', speedSupport, ObdParser.speed);
  Future<ObdReading> readFuel() =>
      _read('012F', '%', fuelSupport, ObdParser.fuel);
  Future<ObdReading> _read(
    String command,
    String unit,
    PidSupport support,
    double Function(String) parse,
  ) async {
    if (support == PidSupport.unsupported) {
      return ObdReading(null, unit, DateTime.now(), unsupported: true);
    }
    if (support == PidSupport.unknown) {
      return ObdReading(
        null,
        unit,
        DateTime.now(),
        supportUnknown: true,
        failure: command == '012F' ? fuelSupportError : null,
        error: command == '012F' && fuelSupportError != null
            ? fuelSupportError.toString()
            : 'PID support is unknown. Complete ECU discovery before polling.',
      );
    }
    try {
      final value = await _parseCommand(command, ObdStage.liveData, parse);
      ecuVerified = true;
      ecuEvidenceObserved = true;
      return ObdReading(value, unit, DateTime.now());
    } catch (e) {
      ecuVerified = false;
      final failure = channel.contextualize(e, command, ObdStage.liveData);
      return ObdReading(
        null,
        unit,
        DateTime.now(),
        error: failure.toString(),
        failure: failure,
      );
    }
  }

  Future<List<String>> retrieveDtcs() async {
    if (!_dtcAvailable) {
      throw ObdFailure(
        dtcLimitation ?? 'Mode 03 unavailable until generic ECU discovery and protocol initialization succeed.',
        reason: ObdFailureReason.protocolUnsupported,
        stage: ObdStage.dtcRead,
        command: '03',
      );
    }
    try {
      final codes = await _parseCommand(
        '03',
        ObdStage.dtcRead,
        (response) => ObdParser.dtcs(response, can: can),
      );
      ecuVerified = true;
      ecuEvidenceObserved = true;
      return codes;
    } catch (_) {
      ecuVerified = false;
      rethrow;
    }
  }

  bool get canClearDtcs =>
      dtcAvailable && channel.allowedCommands.contains('04');

  /// Mode 04 clears all emission-related codes in responding ECUs, not one code.
  /// A positive reply is not proof of repair; the caller must scan again.
  Future<void> clearDtcs() async {
    if (!canClearDtcs) {
      throw UnsupportedError(
        'DTC clearing is unavailable for this ECU profile.',
      );
    }
    await _parseCommand(
      '04',
      ObdStage.dtcClear,
      ObdParser.dtcClearAcknowledgement,
    );
  }
}
