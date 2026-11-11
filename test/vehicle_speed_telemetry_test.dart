import 'package:carcare_mobileapp/bluetooth/transport.dart';
import 'package:carcare_mobileapp/models/obd_vehicle_profile.dart';
import 'package:carcare_mobileapp/obd/elm_channel.dart';
import 'package:carcare_mobileapp/obd/obd_failure.dart';
import 'package:carcare_mobileapp/obd/obd_parser.dart';
import 'package:carcare_mobileapp/obd/obd_session.dart';
import 'package:carcare_mobileapp/services/obd/kwp2000_ecu_service.dart';
import 'package:carcare_mobileapp/services/obd/proton_ems700_session.dart';
import 'package:carcare_mobileapp/ui/debug_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'kwp2000_ecu_service_test.dart' show legacyFrame, legacyResponses;
import 'mock_scanner.dart';
import 'proton_ems700_session_test.dart' show ems700Replies, framedEms700;

Map<String, String> speedResponses() => initialization()
  ..['0100'] = '41 00 00 18 00 01'
  ..['010D'] = '41 0D 3C';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'speed decoder accepts km/h boundaries and rejects unrelated replies',
    () {
      expect(ObdParser.speed('010D\r41 0D 00\r>'), 0);
      expect(ObdParser.speed('410DFF'), 255);
      for (final response in ['41 0C 3C', '41 0D', '41 0D 3C 00', 'NO DATA']) {
        expect(() => ObdParser.speed(response), throwsA(isA<ObdFailure>()));
      }
    },
  );

  test(
    'standard speed follows capability bits and failed reads have no value',
    () async {
      final scanner = MockScanner(speedResponses(), chunked: true);
      final channel = ElmChannel(scanner);
      addTearDown(() async {
        await channel.dispose();
        await scanner.dispose();
      });
      final session = ObdSession(channel);
      await session.initialize();
      expect(session.speedSupported, isTrue);
      final first = await session.readSpeed();
      expect(first.value, 60);
      expect(first.unit, 'km/h');
      scanner.responses['010D'] = '41 0D 5A';
      expect((await session.readSpeed()).value, 90);
      scanner.responses['010D'] = 'NO DATA';
      final failed = await session.readSpeed();
      expect(failed.value, isNull);
      expect(failed.failure?.command, '010D');
      expect(failed.failure?.reason, ObdFailureReason.noData);
      expect(failed.timestamp.isBefore(first.timestamp), isFalse);
      expect(failed.unsupported, isFalse);
    },
  );

  test('unsupported speed does not send 010D', () async {
    final scanner = MockScanner(initialization());
    final channel = ElmChannel(scanner);
    addTearDown(() async {
      await channel.dispose();
      await scanner.dispose();
    });
    final session = ObdSession(channel);
    await session.initialize();
    expect(session.speedSupport, PidSupport.unsupported);
    expect((await session.readSpeed()).unsupported, isTrue);
    expect(scanner.commands, isNot(contains('010D')));
  });

  test('KWP framed speed uses 010D after capability discovery', () async {
    final scanner = MockScanner(
      legacyResponses()
        ..['0100'] = legacyFrame([0x41, 0x00, 0x00, 0x18, 0x00, 0x01])
        ..['010D'] = legacyFrame([0x41, 0x0d, 0x50]),
    );
    final channel = ElmChannel(
      scanner,
      allowedCommands: OBDProfileConfig.protonCamproEms700.allowedCommands,
    );
    final session = KWP2000ECUService.fromChannel(channel);
    addTearDown(() async {
      await session.dispose();
      await channel.dispose();
      await scanner.dispose();
    });
    await session.initialize();
    expect(session.speedSupported, isTrue);
    expect((await session.readSpeed()).value, 80);
    expect(scanner.commands.last, '010D');
  });

  test(
    'EMS700 speed uses its manufacturer definition and replaces failures',
    () async {
      final scanner = MockScanner(
        ems700Replies()..['2210BC'] = framedEms700('2210BC', [50]),
      );
      final channel = ElmChannel(
        scanner,
        allowedCommands:
            OBDProfileConfig.protonEms700CarScanner.allowedCommands,
      );
      final session = ProtonEms700Session(channel);
      addTearDown(() async {
        await session.dispose();
        await channel.dispose();
        await scanner.dispose();
      });
      await session.initialize();
      expect(session.speedSupported, isTrue);
      expect((await session.readSpeed()).value, 60);
      expect(session.sensorReadings[12990012]?.unit, 'km/h');
      expect(scanner.commands.last, '2210BC');
      scanner.responses['2210BC'] = 'NO DATA';
      expect((await session.readSpeed()).value, isNull);
      expect(session.sensorReadings[12990012]?.value, isNull);
      expect(session.sensorReadings[12990012]?.error, isNotNull);
      expect(scanner.commands, isNot(contains('010D')));
    },
  );

  test(
    'polling exposes fresh speed and clears failed and disconnected samples',
    () async {
      final scanner = MockScanner(speedResponses());
      final controller = DebugController(scanner);
      addTearDown(() async {
        await controller.disconnect();
        controller.dispose();
      });
      await controller.connect(
        const ScannerDevice('mock', 'Mock ELM', paired: true),
      );
      await controller.poll();
      expect(controller.speed?.value, 60);
      final first = controller.speed;
      scanner.responses['010D'] = '41 0D 5A';
      await controller.poll();
      expect(controller.speed?.value, 90);
      expect(controller.speed, isNot(same(first)));
      scanner.responses['010D'] = 'NO DATA';
      await controller.poll();
      expect(controller.speed?.value, isNull);
      expect(controller.speed?.failure?.command, '010D');
      scanner.responses['010D'] = '41 0D 1E';
      await controller.poll();
      expect(controller.speed?.value, 30);
      await controller.disconnect();
      expect(controller.speed, isNull);
    },
  );
}
