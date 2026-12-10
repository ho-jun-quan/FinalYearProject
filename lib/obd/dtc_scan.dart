enum DtcStatus { confirmed, pending, permanent, unknown }

/// Only statuses proved by an ECU response are assigned. An empty successful
/// scope is evidence of absence; unavailable/failed scopes never are.
class DtcScan {
  const DtcScan({
    required this.statuses,
    required this.successfulScopes,
    this.limitations = const [],
  });
  final Map<String, Set<DtcStatus>> statuses;
  final Set<DtcStatus> successfulScopes;
  final List<String> limitations;
  List<String> get codes =>
      statuses.keys.where((c) => c != 'P0000').toList()..sort();
}
