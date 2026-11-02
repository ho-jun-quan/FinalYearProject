import 'obd_failure.dart';

/// Full bounded command evidence; UI previews may be shorter than exports.
class CommandRecord {
  const CommandRecord({
    required this.timestamp,
    required this.command,
    required this.stage,
    required this.rawResponse,
    required this.elapsed,
    this.failure,
  });

  final DateTime timestamp;
  final String command;
  final ObdStage stage;
  final String rawResponse;
  final Duration elapsed;
  final ObdFailure? failure;

  String format() => [
    '${timestamp.toIso8601String()} ${stage.label} (${(elapsed.inMicroseconds / 1000000).toStringAsFixed(3)} s)',
    'TX $command',
    'RX ${rawResponse.replaceAll('\r\n', '\n').replaceAll('\r', '\n')}',
    if (failure != null) 'ERROR ${failure!.reason.name}: $failure',
  ].join('\n');
}
