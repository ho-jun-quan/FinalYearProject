import 'package:carcare_mobileapp/bluetooth/transport.dart';
import 'package:carcare_mobileapp/models/obd_vehicle_profile.dart';
import 'package:carcare_mobileapp/models/vehicle_protocol_catalog.dart';
import 'package:carcare_mobileapp/ui/debug_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mock_scanner.dart';
import 'proton_ems700_session_test.dart' show ems700GoldenInit, ems700Replies;

const ems700Device = ScannerDevice('mock', 'Mock ELM', paired: true);

Future<void> closeEms700Controller(
  DebugController controller,
  MockScanner scanner,
) async {
  await controller.disconnect();
  controller.dispose();
  for (var i = 0; i < 100 && scanner.connected; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the Proton EMS700 catalog option enables its dedicated session and sensor readings', () async {
    final scanner = MockScanner(ems700Replies(), chunked: true);
    final controller = DebugController(scanner);
    final option = VehicleProtocolCatalog.values.singleWhere(
      (option) => option.brand == 'Proton' && option.name == 'EMS700 ECU',
    );
    try {
      expect(option.supported, isTrue);
      await controller.selectProtocolOption(option);
      expect(scanner.commands, isEmpty);
      expect(controller.isEms700, isTrue);
      await controller.connect(ems700Device);
      expect(controller.ready, isTrue);
      expect(
        controller.attemptProfile?.profile,
        VehicleProfile.protonEms700CarScanner,
      );
      expect(
        scanner.commands.take(ems700GoldenInit.length).toList(),
        ems700GoldenInit,
      );
      await controller.poll();
      expect(controller.rpm?.value, 997);
      expect(controller.fuel?.unsupported, isTrue);
      expect(controller.dtcAvailable, isTrue);
      await controller.readEms700Sensor(12990000);
      expect(controller.ems700Readings[12990000]?.value, 40);
      expect(controller.transcript, contains('EMS700 ECU'));
      expect(scanner.commands, isNot(contains('0100')));
      expect(scanner.commands, isNot(contains('ATTP0')));
      expect(scanner.commands, isNot(contains('ATTP5')));
      expect(scanner.commands, isNot(contains('3E00')));
      expect(scanner.commands, isNot(contains('03')));
    } finally {
      await closeEms700Controller(controller, scanner);
    }
  });

  test('EMS700 reconnect repeats its own handshake and clears previous sensor values', () async {
    final scanner = MockScanner(ems700Replies());
    final controller = DebugController(scanner);
    try {
      await controller.selectProfile(OBDProfileConfig.protonEms700CarScanner);
      await controller.connect(ems700Device);
      await controller.readEms700Sensor(12990000);
      expect(controller.ems700Readings[12990000]?.value, 40);
      await controller.disconnect();
      expect(controller.ready, isFalse);
      expect(controller.ems700Readings, isEmpty);
      expect(controller.rpm, isNull);
      await controller.connect(ems700Device);
      expect(controller.ready, isTrue);
      expect(
        scanner.commands.where((command) => command == 'ATSH8101F1'),
        hasLength(2),
      );
      expect(
        scanner.commands.where((command) => command == 'ATSP5'),
        hasLength(2),
      );
      expect(scanner.commands, isNot(contains('ATSH8111F1')));
      expect(scanner.commands, isNot(contains('0100')));
      expect(scanner.commands, isNot(contains('ATTP0')));
    } finally {
      await closeEms700Controller(controller, scanner);
    }
  });

  test('diagnostics retries only EMS700 on a fresh connection after final proof failure', () async {
    final scanner = MockScanner(ems700Replies()..['2210AD'] = '83F1017F221228');
    final controller = DebugController(scanner);
    try {
      await controller.selectProfile(OBDProfileConfig.protonEms700CarScanner);
      await controller.connect(ems700Device);
      expect(controller.ready, isFalse);
      expect(controller.canRunDiagnostics, isTrue);
      expect(controller.lastFailure?.command, '2210AD');
      scanner.responses['2210AD'] = '85F1016210ADE80381';
      await controller.runEcuDiagnostics();
      expect(controller.ready, isTrue);
      expect(controller.ecuVerified, isTrue);
      expect(controller.kwpTrialAttempted, isFalse);
      expect(
        controller.attemptProfile?.profile,
        VehicleProfile.protonEms700CarScanner,
      );
      expect(
        scanner.commands.where((command) => command == 'ATZ'),
        hasLength(2),
      );
      expect(
        scanner.commands.where((command) => command == 'ATSH8101F1'),
        hasLength(2),
      );
      expect(scanner.commands, isNot(contains('ATTP0')));
      expect(scanner.commands, isNot(contains('ATTP5')));
      expect(scanner.commands, isNot(contains('0100')));
      expect(controller.records.first.command, 'ATZ');
    } finally {
      await closeEms700Controller(controller, scanner);
    }
  });
}
