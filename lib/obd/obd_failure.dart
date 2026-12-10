import '../bluetooth/transport.dart';

enum ObdFailureReason {
  ecuDiscoveryFailed,
  busInitializationFailed,
  noData,
  commandTimeout,
  writeTimeout,
  malformedResponse,
  transportLost,
  cancelled,
  commandRejected,
  elmVerificationFailed,
  protocolUnsupported,
  ecuRejected,
  budgetExceeded,
}

enum ObdStage {
  adapterInitialization,
  ecuDiscovery,
  protocolIdentification,
  capabilityDiscovery,
  liveData,
  dtcRead,
  dtcClear,
  diagnostics,
  responseParsing,
}

extension ObdStageLabel on ObdStage {
  String get label => switch (this) {
    ObdStage.adapterInitialization => 'ELM setup',
    ObdStage.ecuDiscovery => 'ECU discovery',
    ObdStage.protocolIdentification => 'Protocol identification',
    ObdStage.capabilityDiscovery => 'Capability discovery',
    ObdStage.liveData => 'Live data',
    ObdStage.dtcRead => 'DTC read',
    ObdStage.dtcClear => 'DTC clear',
    ObdStage.diagnostics => 'ECU diagnostics',
    ObdStage.responseParsing => 'Response parsing',
  };
}

class ObdFailure extends DebugFailure {
  const ObdFailure(
    super.message, {
    required this.reason,
    this.stage = ObdStage.responseParsing,
    this.command,
    this.rawResponse,
    this.elapsed,
  });

  final ObdFailureReason reason;
  final ObdStage stage;
  final String? command;
  final String? rawResponse;
  final Duration? elapsed;

  ObdFailure withContext({
    ObdStage? stage,
    String? command,
    String? rawResponse,
    Duration? elapsed,
  }) => ObdFailure(
    message,
    reason: reason,
    stage: stage ?? this.stage,
    command: command ?? this.command,
    rawResponse: rawResponse ?? this.rawResponse,
    elapsed: elapsed ?? this.elapsed,
  );

  @override
  String toString() {
    final context = [
      stage.label,
      ?command,
      if (elapsed != null)
        '${(elapsed!.inMicroseconds / 1000000).toStringAsFixed(2)} s',
    ].join(' • ');
    return '$message [$context]';
  }
}
