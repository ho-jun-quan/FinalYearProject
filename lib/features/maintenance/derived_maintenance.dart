import '../diagnostics/telemetry_repository.dart';
import 'maintenance.dart';
import '../../l10n/locale_controller.dart';
import '../diagnostics/dtc_catalog.dart';

enum DerivedMaintenanceSource { pid, dtc }

class DerivedMaintenanceItem {
  const DerivedMaintenanceItem({
    required this.id,
    required this.name,
    required this.detail,
    required this.displayValue,
    required this.recordedAt,
    required this.source,
    this.code,
    this.lastService,
    this.severe = false,
  });
  final String id;
  final String name;
  final String detail;
  final String displayValue;
  final DateTime recordedAt;
  final DerivedMaintenanceSource source;
  final String? code;
  final ServiceRecord? lastService;
  final bool severe;
  String get localizedName => code == null
      ? CarCareLocale.text(name)
      : severe
          ? DtcCatalog.localizedField(code!, 'affectedSystem', name)
          : DtcCatalog.localizedField(code!, 'technicalDescription', name);

  static List<DerivedMaintenanceItem> fromRecordedData({
    required List<TelemetrySample> samples,
    required FaultSnapshot? faults,
    required List<ServiceRecord> history,
  }) {
    final items = <DerivedMaintenanceItem>[];
    final newest = <String, TelemetrySample>{};
    for (final sample in samples) {
      if (!sample.value.isFinite || sample.timestamp.isAfter(DateTime.now())) {
        continue;
      }
      if (newest[sample.metric] == null ||
          sample.timestamp.isAfter(newest[sample.metric]!.timestamp)) {
        newest[sample.metric] = sample;
      }
    }
    // Explicit ECU service values only. RPM, fuel level and distance since MIL
    // do not identify a maintenance schedule or establish wear/repair.
    const counters = {
      'serviceDistanceRemaining': ('Scheduled service', 'km'),
      'serviceTimeRemaining': ('Scheduled service', 'days'),
      'oilLife': ('Engine oil service', '%'),
      'oilLifeRemaining': ('Engine oil service', '%'),
    };
    for (final entry in counters.entries) {
      final sample = newest[entry.key];
      if (sample == null || sample.unit != entry.value.$2 || sample.value > 0) {
        continue;
      }
      if (sample.unit == '%' && sample.value < 0) continue;
      final id = 'pid:${entry.key}';
      final services = history.where((r) => r.intervalId == id).toList()
        ..sort((a, b) => b.performedAt.compareTo(a.performedAt));
      final last = services.firstOrNull;
      if (last != null && !sample.timestamp.isAfter(last.performedAt)) continue;
      items.add(
        DerivedMaintenanceItem(
          id: id,
          name: entry.value.$1,
          detail:
              'ECU service indicator (${entry.key}). Recorded readings are not live data. '
              'Follow the manufacturer schedule; a manual reset does not reprogram the ECU counter.',
          displayValue: '${sample.value.toStringAsFixed(0)} ${sample.unit}',
          recordedAt: sample.timestamp,
          source: DerivedMaintenanceSource.pid,
          lastService: last,
        ),
      );
    }
    for (final definition in faults?.definitions ?? []) {
      final id = 'dtc:${definition.code}';
      final services = history.where((r) => r.intervalId == id).toList()
        ..sort((a, b) => b.performedAt.compareTo(a.performedAt));
      items.add(
        DerivedMaintenanceItem(
          id: id,
          name: definition.severe
              ? definition.systemCategory ?? 'Undetermined system'
              : definition.description,
          detail: definition.severe
              ? '${definition.metadataText}\nStop immediately when safe. If stationary, avoid driving. Open diagnostic details for the complete fault record.'
              : '${definition.metadataText}\nStatus: ${faults!.statusFor(definition.code).map((s) => s.name).join(', ')}\nClearing a DTC is not proof of repair.',
          displayValue: definition.severe
              ? 'Critical warning'
              : definition.code,
          recordedAt: faults!.timestamp,
          source: DerivedMaintenanceSource.dtc,
          code: definition.code,
          severe: definition.severe,
          lastService: services.firstOrNull,
        ),
      );
    }
    return items;
  }
}
