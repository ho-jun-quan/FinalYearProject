import '../../models/obd_vehicle_profile.dart';
import '../../obd/obd_failure.dart';
import '../../obd/obd_parser.dart';

/// Converts header-on ISO 9141/KWP replies into validated OBD payloads.
/// With ATH1 these protocols expose a checksum as well as their header.
class LegacyObdParser {
  static String normalize(
    String response, {
    required OBDProfileConfig config,
    required String command,
  }) {
    config.validate();
    if (config.profile == VehicleProfile.genericAuto) return response;

    Never malformed(String detail) => throw ObdFailure(
      'Malformed ${config.label} response: $detail.',
      reason: ObdFailureReason.malformedResponse,
      command: command,
      rawResponse: response,
    );

    final payloads = <List<int>>[];
    // Reuse the existing status/echo handling, but do not feed these frames to
    // a PID decoder until addresses, length and checksum have been checked.
    for (final frame in ObdParser.payloads(response, command)) {
      if (frame.length < 5) malformed('missing header, payload or checksum');
      final checksum = frame.take(frame.length - 1).fold(0, (a, b) => a + b);
      if (checksum & 0xff != frame.last) malformed('checksum mismatch');

      var start = 3;
      if (config.protocol == 4 || config.protocol == 5) {
        final validAddress = config.protocol == 4
            ? (frame[0] & 0xc0) == 0x80 && frame[1] == 0xf1 && frame[2] != 0xf1
            : (frame[0] & 0x80) != 0 && frame[1] == 0xf1 && frame[2] == 0x11;
        if (!validAddress) {
          malformed(
            config.protocol == 4
                ? 'expected a physical KWP ECU response addressed to tester F1'
                : 'expected ECU 11 addressed to tester F1',
          );
        }
        var length = frame[0] & 0x3f;
        if (length == 0) {
          if (frame.length < 6) malformed('missing separate KWP length');
          length = frame[3];
          start = 4;
        }
        if (length == 0 || frame.length != start + length + 1) {
          malformed('KWP payload length does not match the frame');
        }
      } else if (config.protocol == 3) {
        if (frame[0] != 0x48 || frame[1] != 0x6b || frame[2] == 0xf1) {
          malformed('expected an ISO 9141 ECU response header 48 6B');
        }
      } else {
        malformed('unsupported legacy protocol ${config.protocol}');
      }
      payloads.add(frame.sublist(start, frame.length - 1));
    }

    return payloads
        .map(
          (data) => data
              .map(
                (byte) => byte.toRadixString(16).padLeft(2, '0').toUpperCase(),
              )
              .join(' '),
        )
        .join('\r');
  }
}
