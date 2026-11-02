import 'package:carcare_mobileapp/models/obd_vehicle_profile.dart';
import 'package:carcare_mobileapp/obd/obd_failure.dart';
import 'package:carcare_mobileapp/obd/obd_parser.dart';
import 'package:carcare_mobileapp/services/obd/legacy_obd_parser.dart';
import 'package:flutter_test/flutter_test.dart';

String frame(List<int> bytes, {bool compact = false}) => [
  ...bytes,
  bytes.fold(0, (a, b) => a + b) & 0xff,
].map((b) => b.toRadixString(16).padLeft(2, '0')).join(compact ? '' : ' ');

String proton(String text, {String command = '010C'}) =>
    LegacyObdParser.normalize(
      text,
      config: OBDProfileConfig.protonCamproEms700,
      command: command,
    );

void main() {
  test('profiles bind only the reviewed protocol/header/baud commands', () {
    expect(OBDProfileConfig.protonCamproEms700.setupCommands, [
      'ATSP5',
      'ATSH8111F1',
      'ATIB10',
    ]);
    expect(OBDProfileConfig.toyotaCorolla2005.setupCommands, [
      'ATSP3',
      'ATSH686AF1',
      'ATIB10',
    ]);
    expect(OBDProfileConfig.genericAuto.setupCommands, ['ATSP0']);
    for (final config in OBDProfileConfig.values) {
      expect(OBDProfileConfig.forProfile(config.profile), same(config));
      expect(config.allowedCommands, containsAll(config.setupCommands));
      expect(config.allowedCommands, isNot(contains('04')));
      expect(config.allowedCommands, isNot(contains('ATSH001122')));
      final maintenance =
          config.profile == VehicleProfile.protonEms700CarScanner
          ? '2210AD'
          : '3E00';
      expect(
        config.allowedCommands.contains(maintenance),
        config.usesTesterPresent,
      );
    }
  });

  test('custom config cannot inject bus settings or unbounded maintenance', () {
    for (final config in [
      const OBDProfileConfig(
        profile: VehicleProfile.protonCamproEms700,
        label: 'Injected header',
        protocol: 5,
        header: '8111F1\r04',
        usesTesterPresent: true,
      ),
      const OBDProfileConfig(
        profile: VehicleProfile.genericAuto,
        label: 'Wrong protocol',
        protocol: 5,
      ),
      const OBDProfileConfig(
        profile: VehicleProfile.protonCamproEms700,
        label: 'Late maintenance',
        protocol: 5,
        header: '8111F1',
        usesTesterPresent: true,
        keepAliveInterval: Duration(seconds: 5),
      ),
    ]) {
      expect(() => config.allowedCommands, throwsArgumentError);
    }
  });

  test('KWP headers/checksum strip after echo and split bus-init status', () {
    final reply = frame([0x84, 0xf1, 0x11, 0x41, 0x0c, 0x1a, 0xf8]);
    final payload = proton('01 0C\rSEARCHING...\rBUS INIT: ...\rOK\r$reply>');
    expect(payload, '41 0C 1A F8');
    expect(ObdParser.rpm(payload), 1726);
    expect(ObdParser.rpm(proton(reply.replaceAll(' ', ''))), 1726);
  });

  test('KWP separate length and Tester Present are preserved', () {
    final reply = frame([0x80, 0xf1, 0x11, 4, 0x41, 0x0c, 0x1a, 0xf8]);
    expect(ObdParser.rpm(proton(reply)), 1726);
    final keepAlive = frame([0x82, 0xf1, 0x11, 0x7e, 0]);
    expect(proton(keepAlive, command: '3E00'), '7E 00');
  });

  test('negative ECU replies stay available to the service decoder', () {
    final reply = frame([0x83, 0xf1, 0x11, 0x7f, 1, 0x11]);
    final payload = proton(reply, command: '0100');
    expect(
      () => ObdParser.pid(payload, 0, 4),
      throwsA(
        isA<ObdFailure>().having(
          (e) => e.reason,
          'reason',
          ObdFailureReason.ecuRejected,
        ),
      ),
    );
  });

  test(
    'KWP rejects missing headers, wrong addresses, lengths and checksum',
    () {
      final valid = frame([0x84, 0xf1, 0x11, 0x41, 0x0c, 0x1a, 0xf8]);
      for (final text in [
        '41 0C 1A F8',
        frame([0x84, 0xf1, 0x12, 0x41, 0x0c, 0x1a, 0xf8]),
        frame([0x84, 0x33, 0x11, 0x41, 0x0c, 0x1a, 0xf8]),
        frame([0x85, 0xf1, 0x11, 0x41, 0x0c, 0x1a, 0xf8]),
        '$valid 00',
        '${valid.substring(0, valid.length - 2)}00',
        valid.substring(0, valid.length - 3),
      ]) {
        expect(() => proton(text), throwsA(isA<ObdFailure>()), reason: text);
      }
    },
  );

  test(
    'Toyota validates ISO 9141 headers and preserves multiple responders',
    () {
      final one = frame([0x48, 0x6b, 0x10, 0x41, 0x0c, 0, 0]);
      final two = frame([0x48, 0x6b, 0x18, 0x41, 0x0c, 0x1a, 0xf8]);
      final normalized = LegacyObdParser.normalize(
        '$one\r$two',
        config: OBDProfileConfig.toyotaCorolla2005,
        command: '010C',
      );
      expect(ObdParser.pid(normalized, 0x0c, 2), [
        [0, 0],
        [0x1a, 0xf8],
      ]);
      for (final header in [
        [0x68, 0x6a, 0xf1],
        [0x48, 0x6b, 0xf1],
      ]) {
        expect(
          () => LegacyObdParser.normalize(
            frame([...header, 0x41, 0x0c, 0, 0]),
            config: OBDProfileConfig.toyotaCorolla2005,
            command: '010C',
          ),
          throwsA(isA<ObdFailure>()),
        );
      }
    },
  );

  test('adapter failures are retained instead of interpreted as payloads', () {
    for (final text in ['NO DATA', 'UNABLE TO CONNECT', 'BUS INIT: ERROR']) {
      expect(() => proton(text), throwsA(isA<ObdFailure>()));
    }
    expect(
      LegacyObdParser.normalize(
        '41 0C 00 00',
        config: OBDProfileConfig.genericAuto,
        command: '010C',
      ),
      '41 0C 00 00',
    );
  });
}
