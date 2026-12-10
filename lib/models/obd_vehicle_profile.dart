enum VehicleProfile {
  protonCamproEms700,
  toyotaCorolla2005,
  genericAuto,
  protonEms700CarScanner,
  toyotaKwp5Baud,
}

/// Reviewed adapter settings. A profile selects a conversation, not proof that
/// a particular vehicle supports its requests.
class OBDProfileConfig {
  const OBDProfileConfig({
    required this.profile,
    required this.label,
    required this.protocol,
    this.header,
    this.discoveryTimeout = const Duration(seconds: 15),
    this.keepAliveInterval = const Duration(milliseconds: 2500),
    this.usesTesterPresent = false,
  });

  final VehicleProfile profile;
  final String label;
  final int protocol;
  final String? header;
  final Duration discoveryTimeout;
  final Duration keepAliveInterval;
  final bool usesTesterPresent;

  static const protonCamproEms700 = OBDProfileConfig(
    profile: VehicleProfile.protonCamproEms700,
    label: 'Proton Campro EMS700',
    protocol: 5,
    header: '8111F1',
    usesTesterPresent: true,
  );

  static const toyotaCorolla2005 = OBDProfileConfig(
    profile: VehicleProfile.toyotaCorolla2005,
    label: 'Toyota Corolla (2005)',
    protocol: 3,
    header: '686AF1',
  );

  static const genericAuto = OBDProfileConfig(
    profile: VehicleProfile.genericAuto,
    label: 'Generic Auto Detect',
    protocol: 0,
    discoveryTimeout: Duration(seconds: 30),
  );

  /// Car Scanner's low-level protocol 4, with ELM factory header/init defaults.
  /// ISO 14230-4 five-baud init is distinct from ISO 9141-2 (3) and fast init (5).
  static const toyotaKwp5Baud = OBDProfileConfig(
    profile: VehicleProfile.toyotaKwp5Baud,
    label: 'Toyota ISO 14230-4 KWP (5 baud init, 10.4 kbaud)',
    protocol: 4,
  );

  /// Exact manufacturer software profile recovered from Car Scanner 2.2.21.
  /// The earlier Campro preset above is a distinct standard-OBD conversation.
  static const protonEms700CarScanner = OBDProfileConfig(
    profile: VehicleProfile.protonEms700CarScanner,
    label: 'Proton EMS700 ECU',
    protocol: 5,
    header: '8101F1',
    usesTesterPresent: true,
  );

  static const ems700Initialization = <String>[
    'ATZ',
    'ATE0',
    'ATH1',
    'ATS0',
    'ATSP5',
    'ATIB10',
    'ATSH8101F1',
    'ATWM8101F13E',
    'ATSW32',
    'ATSRF1',
    'ATAT1',
    'ATST32',
    'ATFI',
    '81',
    '1081',
    '1800FF00',
    '1802FF00',
    '2210AD',
  ];

  static const ems700ReadCommands = <String>{
    '2210AA',
    '2210AB',
    '2210AC',
    '2210AD',
    '2210AE',
    '2210AF',
    '2210B1',
    '2210B3',
    '2210B4',
    '2210B6',
    '2210B9',
    '2210BB',
    '2210BC',
    '2210C4',
    '2210C8',
    '2210CA',
    '2210CC',
    '2210CD',
    '2210CE',
    '2210D4',
    '2210D5',
    '2210D6',
    '2210D7',
    '2210DC',
    '2210DD',
    '2210DE',
    '2210DF',
    '2210E8',
    '2210E9',
    '2210EA',
    '2210EF',
    '22111E',
    '22111F',
    '221120',
    '221121',
    '221167',
    '221168',
    '221169',
    '22116A',
    '22116B',
    '22116C',
    '22116D',
    '22116E',
    '22116F',
    '221170',
    '221171',
    '221172',
    '221173',
    '22117A',
  };

  static const values = [
    protonCamproEms700,
    toyotaCorolla2005,
    genericAuto,
    protonEms700CarScanner,
    toyotaKwp5Baud,
  ];

  static OBDProfileConfig forProfile(VehicleProfile profile) =>
      switch (profile) {
        VehicleProfile.protonCamproEms700 => protonCamproEms700,
        VehicleProfile.toyotaCorolla2005 => toyotaCorolla2005,
        VehicleProfile.genericAuto => genericAuto,
        VehicleProfile.protonEms700CarScanner => protonEms700CarScanner,
        VehicleProfile.toyotaKwp5Baud => toyotaKwp5Baud,
      };

  /// Custom timeouts are supported, but bus addresses and protocols must remain
  /// one of the reviewed combinations. In particular, do not interpolate a
  /// caller-supplied header into the command allowlist.
  void validate() {
    final reviewed = forProfile(profile);
    if (protocol != reviewed.protocol ||
        header != reviewed.header ||
        usesTesterPresent != reviewed.usesTesterPresent) {
      throw ArgumentError('Protocol/header/maintenance must match $profile.');
    }
    if (discoveryTimeout <= Duration.zero ||
        keepAliveInterval <= Duration.zero ||
        usesTesterPresent &&
            keepAliveInterval > const Duration(milliseconds: 2500)) {
      throw ArgumentError(
        'Profile deadlines must be positive and maintenance '
        'must run at least every 2,500 milliseconds.',
      );
    }
  }

  String get protocolCommand {
    validate();
    return 'ATSP$protocol';
  }

  List<String> get setupCommands => List.unmodifiable([
    protocolCommand,
    if (header != null) 'ATSH$header',
    if (protocol == 3 || protocol == 5) 'ATIB10',
    if (profile == VehicleProfile.toyotaKwp5Baud) 'ATAT1',
  ]);

  /// Exact commands only. There is no arbitrary AT/header/ECU command API.
  Set<String> get allowedCommands =>
      profile == VehicleProfile.protonEms700CarScanner
      ? Set.unmodifiable({
          ...ems700Initialization,
          ...ems700ReadCommands,
          'ATI',
          'ATDPN',
          'ATRV',
          'ATDP',
          '14FF00',
        })
      : Set.unmodifiable({
          'ATZ', 'ATI', 'ATE0', 'ATL0', 'ATS1', 'ATH0', 'ATH1', 'ATM0',
          'ATPC', 'ATRV', 'ATDP', 'ATCAF1', 'ATAL', 'ATDPN',
          '0100', '0120', '010C', '010D', '012F', '03', '04', '07', '0A',
          ...setupCommands,
          if (profile == VehicleProfile.toyotaKwp5Baud) 'ATD',
          if (usesTesterPresent) '3E00',
          // Compatibility for the existing generic discovery/trial service.
          if (profile == VehicleProfile.genericAuto) ...{
            'ATTP0',
            'ATTP1',
            'ATTP2',
            'ATTP3',
            'ATTP4',
            'ATTP5',
            'ATTP6',
            'ATTP7',
            'ATTP8',
            'ATTP9',
          },
        });
}
