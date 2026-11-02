import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:carcare_mobileapp/bluetooth/transport.dart';
import 'package:carcare_mobileapp/models/obd_vehicle_profile.dart';
import 'package:carcare_mobileapp/obd/obd_failure.dart';
import 'package:carcare_mobileapp/ui/debug_controller.dart';

import 'mock_scanner.dart';

const device = ScannerDevice('mock', 'Mock ELM', paired: true);

Future<void> until(bool Function() condition) async {
  for (var i = 0; i < 200; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('Expected asynchronous condition did not complete.');
}

class DelayedConnectScanner extends MockScanner {
  DelayedConnectScanner() : super(initialization());
  final firstConnect = Completer<void>();
  var connectCalls = 0;
  @override
  Future<void> connect(ScannerDevice device) async {
    connectCalls++;
    if (connectCalls == 1) await firstConnect.future;
    await super.connect(device);
  }
}

class FailingDisconnectScanner extends MockScanner {
  FailingDisconnectScanner() : super(initialization());
  @override
  Future<void> disconnect() async {
    await super.disconnect();
    throw const DebugFailure('Mock disconnect failed');
  }
}

String legacyFrame(List<int> payload, {bool proton = true}) {
  final bytes = [
    if (proton) ...[
      0x80 | payload.length,
      0xf1,
      0x11,
    ] else ...[
      0x48,
      0x6b,
      0x10,
    ],
    ...payload,
  ];
  final checksum = bytes.fold<int>(0, (sum, byte) => sum + byte) & 0xff;
  return [...bytes, checksum]
      .map((byte) => byte.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join(' ');
}

Map<String, String> legacyInitialization({bool proton = true}) => {
  ...initialization(can: false),
  for (final command in [
    'ATH1',
    'ATSP5',
    'ATSP3',
    'ATSH8111F1',
    'ATSH686AF1',
    'ATIB10',
  ])
    command: 'OK\r',
  'ATDPN': proton ? '5\r' : '3\r',
  '0100': legacyFrame([0x41, 0, 0, 0x10, 0, 1], proton: proton),
  '0120': legacyFrame([0x41, 0x20, 0, 2, 0, 0], proton: proton),
  '010C': legacyFrame([0x41, 0x0c, 0x1a, 0xf8], proton: proton),
  '012F': legacyFrame([0x41, 0x2f, 0x80], proton: proton),
  '03': legacyFrame([0x43, 1, 0x33, 0, 0, 0, 0], proton: proton),
  '3E00': legacyFrame([0x7e, 0]),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('profile selection without scanner does not write commands', () async {
    final scanner = MockScanner(legacyInitialization());
    final controller = DebugController(scanner);
    await controller.selectProfile(OBDProfileConfig.protonCamproEms700);
    expect(
      controller.selectedProfile.profile,
      VehicleProfile.protonCamproEms700,
    );
    expect(scanner.commands, isEmpty);
    expect(controller.attemptProfile, isNull);
    controller.dispose();
    await until(() => !scanner.connected);
  });

  test('selected EMS700 profile drives connect and reconnect without generic fallback', () async {
    final scanner = MockScanner(legacyInitialization());
    final controller = DebugController(scanner);
    await controller.selectProfile(OBDProfileConfig.protonCamproEms700);
    await controller.connect(device);
    expect(controller.ready, isTrue);
    expect(
      controller.attemptProfile?.profile,
      VehicleProfile.protonCamproEms700,
    );
    expect(
      scanner.commands,
      containsAllInOrder(['ATH1', 'ATSP5', 'ATSH8111F1', 'ATIB10', '0100']),
    );
    expect(scanner.commands, isNot(contains('ATTP0')));
    expect(scanner.commands, isNot(contains('ATTP5')));
    expect(controller.kwpTrialAttempted, isFalse);
    await controller.selectProfile(OBDProfileConfig.toyotaCorolla2005);
    expect(
      controller.selectedProfile.profile,
      VehicleProfile.protonCamproEms700,
    );
    await controller.poll();
    expect(controller.rpm?.value, 1726);
    await controller.disconnect();
    await controller.connect(device);
    expect(controller.ready, isTrue);
    expect(
      scanner.commands.where((command) => command == 'ATSP5'),
      hasLength(2),
    );
    expect(
      controller.transcript,
      contains('Attempt profile: Proton Campro EMS700'),
    );
    controller.dispose();
    await until(() => !scanner.connected);
  });

  test(
    'EMS700 diagnostics retries only the selected profile on a fresh socket',
    () async {
      final scanner = MockScanner(
        legacyInitialization()..['0100'] = 'NO DATA\r',
      );
      final controller = DebugController(scanner);
      await controller.selectProfile(OBDProfileConfig.protonCamproEms700);
      await controller.connect(device);
      expect(controller.ready, isFalse);
      await controller.runEcuDiagnostics();
      expect(controller.ready, isFalse);
      expect(controller.elmVerified, isTrue);
      expect(
        scanner.commands.where((command) => command == 'ATSP5'),
        hasLength(2),
      );
      expect(
        scanner.commands.where((command) => command == '0100'),
        hasLength(2),
      );
      expect(scanner.commands, isNot(contains('ATTP0')));
      expect(scanner.commands, isNot(contains('ATTP5')));
      controller.dispose();
      await until(() => !scanner.connected);
    },
  );

  test(
    'profile switching after disconnect starts a clean Toyota session',
    () async {
      final scanner = MockScanner(legacyInitialization());
      final controller = DebugController(scanner);
      await controller.selectProfile(OBDProfileConfig.protonCamproEms700);
      await controller.connect(device);
      await controller.disconnect();
      scanner.responses
        ..clear()
        ..addAll(legacyInitialization(proton: false));
      await controller.selectProfile(OBDProfileConfig.toyotaCorolla2005);
      expect(controller.ready, isTrue);
      expect(
        controller.attemptProfile?.profile,
        VehicleProfile.toyotaCorolla2005,
      );
      expect(
        controller.records.map((record) => record.command),
        containsAllInOrder(['ATSP3', 'ATSH686AF1', 'ATIB10', '0100']),
      );
      expect(
        controller.records.any((record) => record.command == 'ATSH8111F1'),
        isFalse,
      );
      controller.dispose();
      await until(() => !scanner.connected);
    },
  );

  test(
    'reconnect reinitializes ELM and ECU and disconnect clears live values',
    () async {
      final scanner = MockScanner(initialization());
      final controller = DebugController(scanner);
      await controller.connect(device);
      await controller.poll();
      expect(controller.rpm?.value, 1726);
      await controller.disconnect();
      expect(controller.ready, isFalse);
      expect(controller.rpm, isNull);
      expect(
        controller.elmVerified,
        isTrue,
        reason: 'retained as last-attempt evidence',
      );
      expect(controller.bluetoothConnected, isFalse);
      await controller.connect(device);
      expect(scanner.commands.where((c) => c == 'ATZ').length, 2);
      expect(controller.elmVerified && controller.ecuVerified, isTrue);
      controller.dispose();
      await until(() => !scanner.connected);
    },
  );

  test('user terminal discovery failure retains connected ELM and full failing probe', () async {
    final responses = initialization()
      ..['0100'] = 'SEARCHING...\rUNABLE TO CONNECT\r';
    final scanner = MockScanner(responses);
    final controller = DebugController(scanner);
    await controller.connect(device);
    expect(controller.ready, isFalse);
    expect(controller.bluetoothConnected, isTrue);
    expect(controller.elmVerified, isTrue);
    expect(controller.ecuVerified, isFalse);
    expect(controller.state, contains('ELM responding'));
    expect(controller.lastFailure?.reason, ObdFailureReason.ecuDiscoveryFailed);
    expect(controller.lastFailure?.command, '0100');
    expect(controller.lastFailure?.rawResponse, responses['0100']);
    expect(controller.lastFailure?.elapsed, isNotNull);
    expect(controller.adapterVoltage, '12.4V');
    expect(
      scanner.commands.where((command) => command == '0100'),
      hasLength(1),
    );
    expect(scanner.commands, isNot(contains('ATTP5')));
    expect(controller.transcript, contains('SEARCHING...\nUNABLE TO CONNECT'));
    scanner.drop();
    await until(() => controller.state == 'Disconnected');
    expect(controller.bluetoothConnected, isFalse);
    expect(controller.elmVerified, isTrue);
    expect(controller.ready, isFalse);
    controller.dispose();
  });

  test(
    'explicit diagnostics retries a fresh session then a single KWP trial',
    () async {
      final responses = initialization(can: false)
        ..['ATDPN'] = '5\r'
        ..['ATDP'] = 'ISO 14230-4 KWP (fast init)\r';
      final scanner = MockScanner(
        responses,
        queuedResponses: {
          '0100': [
            'SEARCHING...\rUNABLE TO CONNECT\r',
            'SEARCHING...\rUNABLE TO CONNECT\r',
            'BUS INIT: ...OK\r41 00 00 10 00 01\r',
          ],
        },
      );
      final controller = DebugController(scanner);
      await controller.connect(device);
      await controller.runEcuDiagnostics();
      expect(controller.ready, isTrue);
      expect(controller.ecuVerified, isTrue);
      expect(controller.kwpTrialAttempted, isTrue);
      expect(controller.state, contains('KWP fast-init trial verified'));
      expect(
        scanner.commands.where((command) => command == 'ATZ'),
        hasLength(2),
      );
      expect(
        scanner.commands.where((command) => command == 'ATTP0'),
        hasLength(2),
      );
      expect(
        scanner.commands.where((command) => command == 'ATTP5'),
        hasLength(1),
      );
      expect(
        scanner.commands.where((command) => command == 'ATPC'),
        hasLength(1),
      );
      expect(
        scanner.commands.where((command) => command == '0100'),
        hasLength(3),
      );
      expect(
        controller.records.where((record) => record.command == '0100'),
        hasLength(2),
        reason: 'transcript contains only the newest socket attempt',
      );
      await controller.poll();
      expect(controller.rpm?.value, 1726);
      expect(controller.fuel?.value, closeTo(50.196, .001));
      controller.dispose();
    },
  );

  test(
    'exhausted diagnostics keep complete ECU failure and ELM status',
    () async {
      final scanner = MockScanner(
        initialization()..['0100'] = 'UNABLE TO CONNECT\r',
      );
      final controller = DebugController(scanner);
      await controller.connect(device);
      await controller.runEcuDiagnostics();
      expect(controller.ready, isFalse);
      expect(controller.bluetoothConnected, isTrue);
      expect(controller.elmVerified, isTrue);
      expect(controller.ecuVerified, isFalse);
      expect(controller.error, contains('Automatic and KWP'));
      expect(controller.lastFailure?.command, '0100');
      expect(
        controller.records.where((record) => record.command == '0100'),
        hasLength(2),
      );
      controller.dispose();
    },
  );

  test('AT acknowledgement cannot establish ECU success', () async {
    final scanner = MockScanner(initialization()..['0100'] = 'OK\r');
    final controller = DebugController(scanner);
    await controller.connect(device);
    expect(controller.ready, isFalse);
    expect(controller.ecuVerified, isFalse);
    expect(controller.lastFailure?.reason, ObdFailureReason.malformedResponse);
    await controller.runEcuDiagnostics();
    expect(controller.ready, isFalse);
    expect(scanner.commands, isNot(contains('ATTP5')));
    controller.dispose();
  });

  test('unknown fuel capability preserves RPM and formatting limitation disables only DTC', () async {
    final scanner = MockScanner(
      initialization()
        ..['0120'] = 'NO DATA\r'
        ..['ATAL'] = '?\r',
    );
    final controller = DebugController(scanner);
    await controller.connect(device);
    expect(controller.ready, isTrue);
    expect(controller.dtcAvailable, isFalse);
    expect(controller.dtcLimitation, contains('ATAL'));
    await controller.poll();
    expect(controller.rpm?.value, 1726);
    expect(controller.fuel?.supportUnknown, isTrue);
    expect(controller.fuel?.unsupported, isFalse);
    expect(controller.ecuVerified, isTrue);
    expect(scanner.commands, isNot(contains('012F')));
    await controller.retrieveDtcs();
    expect(scanner.commands, isNot(contains('03')));
    controller.dispose();
  });

  test('cancel diagnostics retains full partial probe and cannot start trial or polling', () async {
    final scanner = MockScanner(
      initialization(),
      queuedResponses: {
        '0100': ['UNABLE TO CONNECT\r', null],
      },
    );
    final controller = DebugController(scanner);
    await controller.connect(device);
    final attempt = controller.runEcuDiagnostics();
    await until(
      () => scanner.commands.where((command) => command == '0100').length == 2,
    );
    scanner.respond('SEARCHING...\r', prompt: false);
    await Future<void>.delayed(Duration.zero);
    expect(controller.diagnosing, isTrue);
    await controller.disconnect();
    await attempt;
    expect(controller.state, 'Disconnected');
    expect(controller.busy, isFalse);
    expect(controller.ready, isFalse);
    expect(controller.bluetoothConnected, isFalse);
    expect(scanner.commands, isNot(contains('ATTP5')));
    final cancelled = controller.records.last;
    expect(cancelled.command, '0100');
    expect(cancelled.failure?.reason, ObdFailureReason.cancelled);
    expect(cancelled.rawResponse, 'SEARCHING...\r');
    expect(controller.transcript, contains('ERROR cancelled'));
    expect(controller.transcript, contains('SEARCHING...'));
    controller.dispose();
  });

  test(
    'cancelled native connect is settled before a new connect owns the scanner',
    () async {
      final scanner = DelayedConnectScanner();
      final controller = DebugController(scanner);
      final cancelledAttempt = controller.connect(device);
      await until(() => scanner.connectCalls == 1);
      await controller.disconnect();
      final nextAttempt = controller.connect(device);
      await Future<void>.delayed(const Duration(milliseconds: 2));
      expect(
        scanner.connectCalls,
        1,
        reason: 'native-connect fence waits for stale cleanup',
      );
      scanner.firstConnect.complete();
      await cancelledAttempt;
      await nextAttempt;
      expect(scanner.connectCalls, 2);
      expect(controller.ready, isTrue);
      expect(controller.bluetoothConnected, isTrue);
      expect(scanner.connected, isTrue);
      controller.dispose();
    },
  );

  test('transport loss during a probe is recorded as loss rather than user cancellation', () async {
    final scanner = MockScanner(
      initialization(),
      queuedResponses: {
        '0100': [null],
      },
    );
    final controller = DebugController(scanner);
    final attempt = controller.connect(device);
    await until(() => scanner.commands.contains('0100'));
    scanner.drop();
    await attempt;
    await until(() => controller.state == 'Disconnected');
    final failedProbe = controller.records.lastWhere(
      (record) => record.command == '0100',
    );
    expect(failedProbe.failure?.reason, ObdFailureReason.transportLost);
    expect(controller.lastFailure?.reason, ObdFailureReason.transportLost);
    expect(controller.elmVerified, isTrue);
    expect(controller.ecuVerified, isFalse);
    controller.dispose();
  });

  test(
    'cleanup failures settle connection and produce an actionable error',
    () async {
      final scanner = FailingDisconnectScanner();
      final controller = DebugController(scanner);
      await controller.connect(device);
      expect(controller.busy, isFalse);
      expect(controller.state, 'Disconnected');
      expect(controller.error, contains('Disconnect also failed'));
      expect(controller.error, contains('restart the app'));
      controller.dispose();
    },
  );

  test('copy transcript retains replies beyond concise preview and reports clipboard errors', () async {
    final longReply =
        '${List.filled(80, 'SEARCHING...').join('\r')}\rUNABLE TO CONNECT\r';
    final scanner = MockScanner(initialization()..['0100'] = longReply);
    final controller = DebugController(scanner);
    await controller.connect(device);
    String? copied;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    expect(await controller.copyTranscript(), isTrue);
    expect(copied, contains(longReply.replaceAll('\r', '\n')));
    messenger.setMockMethodCallHandler(SystemChannels.platform, (_) async {
      throw PlatformException(code: 'clipboard-unavailable');
    });
    expect(await controller.copyTranscript(), isFalse);
    expect(controller.copyError, contains('Select and copy'));
    expect(controller.lastFailure?.command, '0100');
    controller.dispose();
  });
}
