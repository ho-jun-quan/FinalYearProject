import 'dart:convert';

import '../../services/obd/ems700_protocol.dart';

import '../diagnostics/dtc_catalog.dart';
import '../diagnostics/telemetry_repository.dart';
import '../maintenance/maintenance.dart';
import '../vehicles/vehicles.dart';

/// A bounded, typed snapshot. Saved samples are history, never implied live data.
class VehicleHealthContext {
  VehicleHealthContext(this.vehicle, this.data, this.samples, this.faults);
  final Vehicle vehicle;
  final Map<String, Object?> data;
  final List<TelemetrySample> samples;
  final List<FaultSnapshot> faults;
  String get json => jsonEncode(data);
  DateTime? get lastTelemetryAt =>
      DateTime.tryParse(data['last_valid_telemetry_at'] as String? ?? '');
}

class VehicleContextBuilder {
  VehicleContextBuilder({
    required this.vehicles,
    required this.telemetry,
    required this.maintenance,
    DateTime Function()? now,
  }) : now = now ?? DateTime.now;
  final VehicleRepository vehicles;
  final TelemetryDataSource telemetry;
  final MaintenanceRepository maintenance;
  final DateTime Function() now;
  static final metrics = <String, (String, double, double)>{
    'rpm': ('rpm', 0, 16383.75),
    'fuel': ('%', 0, 100),
    'speed': ('km/h', 0, 255),
    'coolant': ('°C', -40, 215),
    'coolantTemperature': ('°C', -40, 215),
    'intakeTemperature': ('°C', -40, 215),
    'throttle': ('%', 0, 100),
    'engineLoad': ('%', 0, 100),
    'voltage': ('V', 0, 32),
    'map': ('kPa', 0, 255),
    // Reuse the scanner's manufacturer PID catalog. Blank source units remain
    // explicitly unknown; the assistant does not infer a conversion or diagnosis.
    for (final sensor in ems700Sensors)
      'ems700:${sensor.id}': (
        sensor.unit,
        double.negativeInfinity,
        double.infinity,
      ),
  };

  static String safeLabel(String value, {int max = 64}) {
    final safe = value.replaceAll(RegExp(r'[^a-zA-Z0-9 ._()/\-]'), '').trim();
    return safe.substring(0, safe.length.clamp(0, max));
  }

  Future<VehicleHealthContext> build(
    int ownerId,
    String vehicleId, {
    bool scannerConnected = false,
    bool urgentWarning = false,
    Set<String> unsupportedMetrics = const {},
  }) async {
    final vehicle = (await vehicles.list(ownerId))
        .where((v) => v.id == vehicleId && v.ownerId == ownerId)
        .firstOrNull;
    if (vehicle == null) {
      throw StateError('Select a vehicle belonging to this account.');
    }
    final instant = now().toUtc();
    final raw = await telemetry.samples(ownerId, vehicleId, limit: 120);
    final samples =
        raw
            .where(
              (s) =>
                  s.vehicleId == vehicleId &&
                  metrics.containsKey(s.metric) &&
                  s.unit == metrics[s.metric]!.$1 &&
                  s.value.isFinite &&
                  s.value >= metrics[s.metric]!.$2 &&
                  s.value <= metrics[s.metric]!.$3 &&
                  !s.timestamp.isAfter(instant),
            )
            .toList()
          ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    final scans =
        (await telemetry.faultHistory(ownerId, vehicleId))
            .where(
              (f) => f.vehicleId == vehicleId && !f.timestamp.isAfter(instant),
            )
            .toList()
          ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    final latest = scans.firstOrNull;
    final allIntervals = (await maintenance.list(
      ownerId,
      vehicleId,
    )).where((i) => i.vehicleId == vehicleId).toList();
    final dueIntervals = allIntervals
        .where(
          (i) =>
              i.status(vehicle.mileage, now: instant).due ||
              i.status(vehicle.mileage, now: instant).dueSoon,
        )
        .toList();
    final intervals = dueIntervals.take(12);
    Map<String, Object?> reading(String metric) {
      final sample = samples.where((s) => s.metric == metric).firstOrNull;
      final age = sample == null
          ? null
          : instant.difference(sample.timestamp).inMilliseconds / 1000;
      return {
        'value': sample?.value,
        'unit': metrics[metric]!.$1,
        'recorded_at': sample?.timestamp.toUtc().toIso8601String(),
        'age_s': age,
        'state': unsupportedMetrics.contains(metric)
            ? 'unsupported'
            : sample == null
            ? 'missing'
            : age! > 30
            ? 'stale'
            : 'recorded',
        'missing': sample == null,
        'live': false,
      };
    }

    final data = <String, Object?>{
      'schema_version': 'carcare-context-1',
      'as_of': instant.toIso8601String(),
      'vehicle': {
        'make': safeLabel(vehicle.make),
        'model': safeLabel(vehicle.model),
        'year': vehicle.year,
      },
      'scanner_connected': scannerConnected,
      'urgent_warning_reported': urgentWarning,
      'last_valid_telemetry_at': samples.firstOrNull?.timestamp
          .toUtc()
          .toIso8601String(),
      'rpm': reading('rpm'),
      'fuel': reading('fuel'),
      'mileage': {
        'value': vehicle.estimatedOdometerKm,
        'unit': 'km',
        'source': vehicle.mileageEstimated
            ? 'speed_integration_estimate'
            : 'manual_record',
        'recorded_at': null,
        'timestamp_missing': true,
      },
      'historical_pids': [
        for (final s in samples.take(16))
          {
            'metric': s.metric,
            'value': s.value,
            'unit': s.unit,
            'recorded_at': s.timestamp.toUtc().toIso8601String(),
            'supported_when_recorded': true,
            'unit_missing': s.unit.isEmpty,
          },
      ],
      'dtc_scan': {
        'recorded_at': latest?.timestamp.toUtc().toIso8601String(),
        'state': latest == null ? 'missing' : 'recorded',
        'active_status': 'unknown',
        'completeness': 'unknown',
        'codes': [
          for (final c
              in (latest?.codes ?? <String>[])
                  .where(DtcCatalog.isValidCode)
                  .take(12))
            c.toUpperCase(),
        ],
      },
      'maintenance': [
        for (final i in intervals)
          if (i.status(vehicle.mileage, now: instant).due ||
              i.status(vehicle.mileage, now: instant).dueSoon)
            {
              'name': safeLabel(i.name),
              'status': i.status(vehicle.mileage, now: instant).label,
              'baseline_at': i.baselineDate.toUtc().toIso8601String(),
              'baseline_km': i.baselineMileage,
              'km_interval': i.kmInterval,
              'days_interval': i.daysInterval,
              'schedule_source': 'user_record',
            },
      ],
      'missing_flags': {
        'rpm': samples.every((s) => s.metric != 'rpm'),
        'fuel': samples.every((s) => s.metric != 'fuel'),
        'dtc_scan': latest == null,
        'active_dtc_status': true,
        'mileage_timestamp': true,
        'pid_support_catalog': true,
      },
      'unsupported_pids':
          unsupportedMetrics.where(metrics.containsKey).take(12).toList()
            ..sort(),
      'rejected_sample_count': raw.length - samples.length,
      'limits': {
        'samples_examined': 120,
        'historical_samples': 16,
        'dtcs': 12,
        'maintenance_items': 12,
      },
      'truncation': {
        'telemetry_limit_reached': raw.length >= 120,
        'dtcs': (latest?.codes.length ?? 0) > 12,
        'maintenance': dueIntervals.length > 12,
      },
    };
    return VehicleHealthContext(
      vehicle,
      data,
      List.unmodifiable(samples),
      List.unmodifiable(scans.take(12)),
    );
  }
}
