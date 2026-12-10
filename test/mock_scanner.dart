import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:carcare_mobileapp/bluetooth/transport.dart';

class MockScanner implements ScannerTransport {
  MockScanner(
    this.responses, {
    this.chunked = false,
    this.delay = Duration.zero,
    this.stallWrites = false,
    Map<String, List<String?>>? queuedResponses,
    this.responseDelays = const {},
  }) : queuedResponses = {
         for (final entry
             in (queuedResponses ?? <String, List<String?>>{}).entries)
           entry.key: List<String?>.of(entry.value),
       };
  final Map<String, String> responses;
  final bool chunked;
  final Duration delay;
  final bool stallWrites;
  final Map<String, List<String?>> queuedResponses;
  final Map<String, Duration> responseDelays;
  bool _disposed = false;
  int _generation = 0;
  final commands = <String>[];
  final _input = StreamController<Uint8List>.broadcast();
  final _states = StreamController<bool>.broadcast();
  final List<Timer> _timers = [];
  @override
  bool connected = true;
  @override
  Stream<Uint8List> get input => _input.stream;
  @override
  Stream<bool> get connectionChanges => _states.stream;
  @override
  Future<List<ScannerDevice>> scan() async => [
    const ScannerDevice('mock', 'Mock ELM', paired: true),
  ];
  @override
  Future<void> connect(ScannerDevice device) async {
    connected = true;
    _states.add(true);
  }

  @override
  Future<void> disconnect() async {
    _generation++;
    for (final timer in _timers) {
      timer.cancel();
    }
    connected = false;
    _states.add(false);
  }

  @override
  Future<void> openSettings() async {}
  @override
  Future<void> write(Uint8List bytes) async {
    final command = ascii.decode(bytes).trim();
    commands.add(command);
    if (stallWrites) return Completer<void>().future;
    final queue = queuedResponses[command];
    final text = queue != null && queue.isNotEmpty
        ? queue.removeAt(0)
        : responses[command];
    if (text == null) return;
    final generation = _generation;
    void send() {
      if (_disposed || !connected || generation != _generation) return;
      if (chunked) {
        for (final code in ascii.encode('$text>')) {
          _input.add(Uint8List.fromList([code]));
        }
      } else {
        _input.add(Uint8List.fromList(ascii.encode('$text>')));
      }
    }

    final responseDelay = responseDelays[command] ?? delay;
    if (responseDelay == Duration.zero) {
      send();
    } else {
      _timers.add(Timer(responseDelay, send));
    }
  }

  void drop() {
    connected = false;
    _states.add(false);
  }

  void respond(String text, {bool prompt = true}) {
    _input.add(Uint8List.fromList(ascii.encode('$text${prompt ? '>' : ''}')));
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    for (final timer in _timers) {
      timer.cancel();
    }
    await _input.close();
    await _states.close();
  }
}

Map<String, String> initialization({bool can = true}) => {
  'ATZ': 'ELM327 v1.5\r',
  'ATI': 'ATI\rELM327 v1.5\r',
  for (final command in [
    'ATE0',
    'ATL0',
    'ATS1',
    'ATH0',
    'ATSP0',
    'ATM0',
    'ATTP0',
    'ATTP5',
    'ATPC',
    'ATCAF1',
    'ATAL',
  ])
    command: 'OK\r',
  '0100': 'SEARCHING...\r41 00 00 10 00 01\r',
  '0120': '41 20 00 02 00 00\r',
  'ATDPN': can ? 'A6\r' : '3\r',
  'ATDP': can
      ? 'AUTO, ISO 15765-4 CAN (11 bit ID, 500 kbaud)\r'
      : 'ISO 9141-2\r',
  'ATRV': '12.4V\r',
  '010C': '41 0C 1A F8\r',
  '012F': '41 2F 80\r',
  '03': can ? '43 01 01 33\r' : '43 01 33 00 00 00 00\r',
  '07': can ? '47 00\r' : '47 00 00\r',
  '0A': can ? '4A 00\r' : '4A 00 00\r',
};
