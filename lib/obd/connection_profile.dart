enum ConnectionProfile {
  genericAutomatic(0, 'Generic automatic', Duration(seconds: 30)),
  kwpFastInitTrial(
    5,
    'KWP fast-init trial (experimental)',
    Duration(seconds: 15),
  );

  const ConnectionProfile(this.protocol, this.label, this.discoveryTimeout);
  final int protocol;
  final String label;
  final Duration discoveryTimeout;

  static const enhancedProtonLimitation =
      'Proton BLM enhanced profile unavailable. Verified ECU initialization, '
      'request and response details are required. The KWP trial uses generic '
      'OBD requests and does not guarantee Kingbolen compatibility.';
}
