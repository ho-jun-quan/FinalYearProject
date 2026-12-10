import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../bluetooth/transport.dart';
import 'command_record.dart';
import 'obd_failure.dart';

/// One in-flight command; complete replies end at the ELM '>' prompt.
/// Host timeout/cancellation poisons the channel so late data cannot be reused.
class ElmChannel {
  ElmChannel(
    this.transport, {
    this.timeout = const Duration(seconds: 8),
    this.log,
    this.onRecord,
    Set<String>? allowedCommands,
  }) : allowedCommands = Set.unmodifiable(allowedCommands ?? defaultCommands) {
    _subscription = transport.input.listen(
      _receive,
      onError: (Object e) => _fail(
        ObdFailure(
          'Scanner stream failed: $e. Check power and reconnect.',
          reason: ObdFailureReason.transportLost,
        ),
      ),
      onDone: () => _fail(
        const ObdFailure(
          'Scanner stream closed. Reconnect.',
          reason: ObdFailureReason.transportLost,
        ),
      ),
    );
    _connection = transport.connectionChanges.listen((connected) {
      if (!connected) {
        _fail(
          const ObdFailure(
            'Bluetooth connection lost. Check power and reconnect.',
            reason: ObdFailureReason.transportLost,
          ),
        );
      }
    });
  }

  final ScannerTransport transport;
  final Duration timeout;
  final void Function(String)? log;
  final void Function(CommandRecord)? onRecord;
  final Set<String> allowedCommands;
  static const defaultCommands = {
    'ATZ',
    'ATI',
    'ATE0',
    'ATL0',
    'ATS1',
    'ATH0',
    'ATSP0',
    'ATM0',
    'ATTP0',
    'ATTP5',
    'ATPC',
    'ATRV',
    'ATDP',
    'ATCAF1',
    'ATAL',
    'ATDPN',
    '0100',
    '0120',
    '010C',
    '010D',
    '012F',
    '03',
    '07',
    '0A',
    '04',
  };
  late final StreamSubscription<Uint8List> _subscription;
  late final StreamSubscription<bool> _connection;
  Completer<String>? _pending;
  String _buffer = '';
  String _reply = '';
  Future<void> _tail = Future.value();
  bool _invalid = false;
  CommandRecord? lastRecord;
  bool get valid => !_invalid;

  void _fail(Object error) {
    _invalid = true;
    final pending = _pending;
    if (pending != null && !pending.isCompleted) pending.completeError(error);
  }

  void _receive(Uint8List bytes) {
    if (_pending == null || _invalid || _pending!.isCompleted) return;
    _buffer += ascii.decode(bytes, allowInvalid: true);
    if (_buffer.length > 32768) {
      _buffer = _buffer.substring(0, 32768);
      _fail(
        const ObdFailure(
          'Malformed response: scanner reply exceeds 32 KiB. Reconnect.',
          reason: ObdFailureReason.malformedResponse,
        ),
      );
      return;
    }
    final prompt = _buffer.indexOf('>');
    if (prompt >= 0) {
      _reply = _buffer.substring(0, prompt);
      _pending!.complete(_reply);
      _buffer = '';
    }
  }

  Future<String> command(
    String command, {
    Duration? timeout,
    ObdStage stage = ObdStage.adapterInitialization,
  }) {
    // Commands are exact, reviewed strings; never accept a multi-command write.
    if (!allowedCommands.contains(command) ||
        !RegExp(r'^[A-Z0-9]+$').hasMatch(command)) {
      return Future.error(
        ObdFailure(
          'Command is outside the reviewed diagnostic allowlist.',
          reason: ObdFailureReason.commandRejected,
          stage: stage,
          command: command,
        ),
      );
    }
    final budget = timeout ?? this.timeout;
    if (budget <= Duration.zero) {
      return Future.error(
        ObdFailure(
          'Command budget expired. Start a fresh diagnostic attempt.',
          reason: ObdFailureReason.budgetExceeded,
          stage: stage,
          command: command,
        ),
      );
    }
    final result = _tail.then((_) => _execute(command, budget, stage));
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  ObdFailure contextualize(Object error, String command, ObdStage stage) {
    final record = lastRecord?.command == command ? lastRecord : null;
    final failure = error is ObdFailure
        ? error
        : ObdFailure(
            error.toString(),
            reason: ObdFailureReason.malformedResponse,
          );
    return failure.withContext(
      stage: stage,
      command: command,
      rawResponse: record?.rawResponse,
      elapsed: record?.elapsed,
    );
  }

  Future<String> _execute(
    String command,
    Duration budget,
    ObdStage stage,
  ) async {
    if (_invalid || !transport.connected) {
      throw ObdFailure(
        'ELM session invalid or disconnected. Reconnect before retrying.',
        reason: ObdFailureReason.transportLost,
        stage: stage,
        command: command,
      );
    }
    final timestamp = DateTime.now();
    final stopwatch = Stopwatch()..start();
    final pending = Completer<String>();
    _pending = pending;
    _buffer = _reply = '';
    ObdFailure? failure;
    log?.call('TX $command • ${stage.label}');
    final response = pending.future.timeout(
      budget,
      onTimeout: () {
        _invalid = true;
        throw ObdFailure(
          'Timeout waiting for $command / ELM prompt. Check ignition, power and reconnect.',
          reason: ObdFailureReason.commandTimeout,
        );
      },
    );
    try {
      final writeBudget = budget < timeout ? budget : timeout;
      final results = await Future.wait<Object?>([
        response,
        Future<void>.sync(
          () => transport.write(Uint8List.fromList(ascii.encode('$command\r'))),
        ).timeout(
          writeBudget,
          onTimeout: () {
            throw const ObdFailure(
              'Bluetooth write timeout. Check scanner power and reconnect.',
              reason: ObdFailureReason.writeTimeout,
            );
          },
        ),
      ], eagerError: true);
      final text = results.first as String;
      log?.call('RX ${text.replaceAll(RegExp(r'[\r\n]+'), ' | ').trim()}');
      return text;
    } catch (e) {
      final typed = e is ObdFailure
          ? e
          : ObdFailure(
              'Scanner transport failed: $e. Reconnect.',
              reason: ObdFailureReason.transportLost,
            );
      failure = typed.withContext(
        stage: stage,
        command: command,
        rawResponse: _reply.isNotEmpty ? _reply : _buffer,
        elapsed: stopwatch.elapsed,
      );
      _fail(failure);
      throw failure;
    } finally {
      stopwatch.stop();
      final record = CommandRecord(
        timestamp: timestamp,
        command: command,
        stage: stage,
        rawResponse: _reply.isNotEmpty ? _reply : _buffer,
        elapsed: stopwatch.elapsed,
        failure: failure,
      );
      lastRecord = record;
      onRecord?.call(record);
      _pending = null;
      _buffer = _reply = '';
    }
  }

  void cancel() => _fail(
    const ObdFailure(
      'Session cancelled. Reconnect before issuing another command.',
      reason: ObdFailureReason.cancelled,
    ),
  );

  Future<void> dispose() async {
    cancel();
    try {
      await _subscription.cancel();
    } finally {
      await _connection.cancel();
    }
  }
}
