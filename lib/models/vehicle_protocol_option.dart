import 'obd_vehicle_profile.dart';

/// Selector metadata recovered from Car Scanner 2.2.21. This is deliberately
/// separate from CarCare's reviewed command configurations.
class VehicleProtocolOption {
  const VehicleProtocolOption({
    required this.id,
    required this.brand,
    required this.name,
    required this.description,
    required this.sourceInitSequence,
    required this.sourceCheckCommand,
    required this.sourceProtocol,
    required this.sourceHeader,
    required this.sourceModePrefix,
    required this.sourceTesterPresent,
    required this.experimental,
    this.connectionConfig,
    this.isObdProtocol = false,
    this.elmProtocolNumber,
  });

  final String id;
  final String brand;
  final String name;
  final String description;
  final String sourceInitSequence;
  final String sourceCheckCommand;
  final int sourceProtocol;
  final String sourceHeader;
  final String sourceModePrefix;
  final String sourceTesterPresent;
  final bool experimental;
  final OBDProfileConfig? connectionConfig;
  final bool isObdProtocol;

  /// Fixed ELM OBD protocol number for a debug attempt, including 0=automatic.
  final int? elmProtocolNumber;

  bool get supported => connectionConfig != null;
  String get availability {
    final protocolNumber = elmProtocolNumber;
    if (isObdProtocol && protocolNumber != null && protocolNumber != 4) {
      return protocolNumber == 0
          ? 'Attempts automatic ELM protocol search, then verifies the ECU '
                'with standard OBD Mode 01.'
          : 'Attempts fixed ELM protocol $protocolNumber, then verifies '
                'the ECU with standard OBD Mode 01.';
    }
    if (connectionConfig?.profile == VehicleProfile.toyotaKwp5Baud) {
      return 'Fixed KWP 5-baud initialization at 10.4 kbaud. '
          'Standard OBD RPM, fuel level when supported, and read-only trouble codes.';
    }
    if (connectionConfig?.profile == VehicleProfile.protonEms700CarScanner) {
      return 'EMS700 K-line connection and manufacturer sensor readings via ELM327. '
          'Includes read-only KWP trouble-code retrieval. Fuel level is not defined.';
    }
    if (supported) {
      return 'Standard OBD readings only. Extra sensors are not included.';
    }
    if (experimental) {
      return 'Development profile. Vehicle connection is unavailable in CarCare.';
    }
    return 'The software decoder for this profile is not implemented in CarCare. '
        'Vehicle connection is unavailable.';
  }
}
