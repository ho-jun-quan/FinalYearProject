import '../../core/storage/record_store.dart';
import '../../obd/dtc_scan.dart';
import 'dtc_catalog.dart';

/// Device-local, account/vehicle-scoped episodes. No connection or lifecycle
/// event calls observe: only successful ECU scan scopes can establish absence.
class DtcAlertState {
  DtcAlertState(this.store, this.ownerId, this.vehicleId);
  final RecordStore store;
  final int ownerId;
  final String vehicleId;
  final Map<String, Map<String, Object?>> _faults = {};
  final Map<String, int> presented = {};

  Future<void> load() async {
    _faults.clear();
    presented.clear();
    final rows = await store.list(
      ownerId,
      'dtcAlertState',
      vehicleId: vehicleId,
    );
    final row = rows.where((r) => r['id'] == vehicleId).firstOrNull;
    if (row == null) return;
    final faults = row['faults'] as Map? ?? {};
    for (final entry in faults.entries) {
      _faults[entry.key as String] = Map<String, Object?>.from(
        entry.value as Map,
      );
    }
    presented.addAll(
      (row['presented'] as Map? ?? {}).map(
        (key, value) => MapEntry(key as String, value as int),
      ),
    );
  }

  Future<void> _save() => store.put(ownerId, 'dtcAlertState', vehicleId, {
    'vehicleId': vehicleId,
    'faults': _faults,
    'presented': presented,
  }, vehicleId: vehicleId);

  Future<Set<String>> observe(
    DtcScan scan,
    Map<String, DtcDefinition> definitions,
  ) async {
    final newlyCritical = <String>{};
    final successful = scan.successfulScopes.map((s) => s.name).toSet();
    for (final entry in _faults.entries) {
      final previousScopes = (entry.value['statuses'] as List? ?? [])
          .cast<String>()
          .toSet();
      // A pending/permanent or unavailable scope cannot prove disappearance.
      if (!scan.statuses.containsKey(entry.key) &&
          previousScopes.isNotEmpty &&
          successful.containsAll(previousScopes)) {
        entry.value['present'] = false;
        entry.value['acknowledged'] = false;
      }
    }
    for (final code in scan.codes) {
      final fault = _faults.putIfAbsent(
        code,
        () => {
          'present': false,
          'acknowledged': false,
          'episode': 0,
          'statuses': <String>[],
        },
      );
      if (fault['present'] != true) {
        fault['episode'] = (fault['episode'] as int) + 1;
        fault['acknowledged'] = false;
      }
      fault['present'] = true;
      final scopes = (fault['statuses'] as List).cast<String>().toSet()
        ..removeAll(successful);
      scopes.addAll(scan.statuses[code]!.map((s) => s.name));
      fault['statuses'] = scopes.toList();
      final episode = fault['episode'] as int;
      if (scan.statuses[code]!.contains(DtcStatus.confirmed) &&
          definitions[code]?.severe == true &&
          fault['acknowledged'] != true) {
        if (presented[code] != episode) newlyCritical.add(code);
        presented[code] = episode;
      }
    }
    await _save();
    return newlyCritical;
  }

  Future<void> acknowledge(Map<String, int> shown) async {
    for (final entry in shown.entries) {
      final fault = _faults[entry.key];
      if (fault?['episode'] == entry.value && fault?['present'] == true) {
        fault!['acknowledged'] = true;
      }
      if (presented[entry.key] == entry.value) presented.remove(entry.key);
    }
    await _save();
  }
}
