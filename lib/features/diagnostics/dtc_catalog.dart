import 'dart:convert';

import 'package:flutter/services.dart';
import '../../l10n/locale_controller.dart';

enum FaultSeverity { information, warning, severe }

class DtcDefinition {
  const DtcDefinition(
    this.code,
    this.description,
    this.advice,
    this.severity, {
    this.systemCategory,
    this.defaultTasks = const [],
    this.explanation =
        'A vehicle computer reported a fault. Workshop diagnosis is needed.',
    this.referenceSeverity = 'Undetermined',
    this.drive = 'Undetermined',
    this.manufacturerSpecific = false,
    this.source = 'Existing verified description',
  });
  final String code;
  final String description;
  final String advice;
  final FaultSeverity severity;
  final String? systemCategory;
  final List<String> defaultTasks;
  final String explanation;
  final String referenceSeverity;
  final String drive;
  final bool manufacturerSpecific;
  final String source;
  String get localizedDescription => DtcCatalog.localizedField(code, 'technicalDescription', description);
  String get localizedExplanation => DtcCatalog.localizedField(code, 'plainEnglishExplanation', explanation);
  String get localizedDetailsText => [
    localizedExplanation,
    '${CarCareLocale.text('System:')} ${DtcCatalog.localizedField(code, 'affectedSystem', systemCategory ?? 'Undetermined')}',
    '${CarCareLocale.text('Severity:')} ${DtcCatalog.localizedField(code, 'severity', referenceSeverity)}',
    '${CarCareLocale.text('Driving recommendation:')} ${DtcCatalog.localizedField(code, 'drivingRecommendation', advice)}',
    if (manufacturerSpecific) CarCareLocale.text('Manufacturer-specific: meaning can vary by vehicle; this is the reference meaning.'),
    '${CarCareLocale.text('Source:')} $source',
  ].join('\n');
  String get localizedMetadataText => '$code · $localizedDescription\n$localizedDetailsText';
  // Alert eligibility comes only from the supplied document's DRIVE? column.
  bool get severe => drive == 'No';
  String get metadataText => '$code · $description\n$detailsText';
  String get detailsText => [
    explanation,
    'System: ${systemCategory ?? 'Undetermined'}',
    'Severity: $referenceSeverity',
    'Driving recommendation: $advice',
    if (manufacturerSpecific) 'Manufacturer-specific: meaning can vary by vehicle; this is the reference meaning.',
    'Source: $source',
  ].join('\n');

  static DtcDefinition fromProtocol(Map<String, Object?> row) {
    final code = (row['code'] as String).trim().toUpperCase();
    final fallback = DtcCatalog.lookup(code);
    final level = switch ((row['severity'] as String? ?? '').toLowerCase()) {
      'critical' || 'high' || 'severe' => FaultSeverity.severe,
      'low' || 'information' => FaultSeverity.information,
      _ => FaultSeverity.warning,
    };
    final tasks = row['defaultTasks'];
    return DtcDefinition(
      code,
      row['description'] as String? ?? fallback.description,
      fallback.advice,
      level.index > fallback.severity.index ? level : fallback.severity,
      systemCategory:
          row['systemCategory'] as String? ?? fallback.systemCategory,
      defaultTasks: tasks is List
          ? [
              for (final task in tasks)
                if (task is String)
                  task
                else if (task is Map && task['description'] is String)
                  task['description'] as String,
            ]
          : const [],
      explanation:
          row['plainEnglishExplanation'] as String? ?? fallback.explanation,
      referenceSeverity: fallback.referenceSeverity,
      drive: fallback.drive,
      manufacturerSpecific: fallback.manufacturerSpecific,
      source:
          'Vehicle/workshop definition; driving classification: ${fallback.source}',
    );
  }
}

/// Offline generic SAE reference. A reported condition is not a diagnosis.
abstract final class DtcCatalog {
  static final Map<String, Map<String, String>> _malay = {};
  /// Read-time presentation only: severity, drive flags and wire values never
  /// depend on a translated description.
  static String localizedField(String code, String field, String fallback) {
    if (CarCareLocale.locale.languageCode != 'ms') return fallback;
    return _malay[code]?[field] ?? CarCareLocale.text(fallback);
  }
  static Map<String, DtcDefinition> _reference = {};
  static Future<void>? _loading;
  static Future<void> load() {
    if (_reference.isNotEmpty) return Future.value();
    return _loading ??= _load().catchError((Object error) {
      _loading = null;
      throw error;
    });
  }

  static Future<void> _load() async {
    final bytes = await rootBundle.load(
      'assets/diagnostics/dtc_reference.json',
    );
    final data = jsonDecode(
      utf8.decode(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      ),
    ) as Map<String, dynamic>;
    final rows = (data['entries'] as List).cast<Map<String, dynamic>>();
    for (final row in rows) {
      final localized = (row['localizations'] as Map?)?['ms_MY'];
      if (localized is Map) {
        _malay[row['code'] as String] = localized.map(
          (key, value) => MapEntry(key as String, value as String));
      }
    }
    if (rows.length != 1387 ||
        rows.map((r) => r['code']).toSet().length != 1387) {
      throw StateError('The bundled DTC reference is incomplete.');
    }
    _reference = {
      for (final row in rows)
        row['code'] as String: DtcDefinition(
          row['code'] as String,
          row['technicalDescription'] as String,
          row['drivingRecommendation'] as String,
          switch (row['severity']) {
            'Critical' || 'High' => FaultSeverity.severe,
            'Medium' => FaultSeverity.warning,
            _ => FaultSeverity.information,
          },
          systemCategory: row['affectedSystem'] as String,
          explanation: row['plainEnglishExplanation'] as String,
          referenceSeverity: row['severity'] as String,
          drive: row['drive'] as String,
          manufacturerSpecific: row['manufacturerSpecific'] as bool,
          source: 'Complete OBD2 codes list (2026), page ${row['sourcePage']}',
        ),
    };
  }

  static int get entryCount => _reference.length;
  static const _definitions = <String, DtcDefinition>{
    'P0100': DtcDefinition(
      'P0100',
      'Mass or volume air flow circuit',
      'Arrange inspection of the air-flow circuit and intake system.',
      FaultSeverity.warning,
    ),
    'P0115': DtcDefinition(
      'P0115',
      'Engine coolant temperature circuit',
      'Check the temperature gauge and arrange a professional inspection.',
      FaultSeverity.warning,
    ),
    'P0128': DtcDefinition(
      'P0128',
      'Coolant below thermostat regulating temperature',
      'Arrange an inspection of the cooling system.',
      FaultSeverity.warning,
    ),
    'P0130': DtcDefinition(
      'P0130',
      'Oxygen sensor circuit (bank 1, sensor 1)',
      'Arrange a workshop diagnosis; the code does not identify a failed part.',
      FaultSeverity.warning,
    ),
    'P0171': DtcDefinition(
      'P0171',
      'System too lean (bank 1)',
      'Arrange inspection of the intake and fuel systems.',
      FaultSeverity.warning,
    ),
    'P0172': DtcDefinition(
      'P0172',
      'System too rich (bank 1)',
      'Arrange inspection of the fuel and air-metering systems.',
      FaultSeverity.warning,
    ),
    'P0217': DtcDefinition(
      'P0217',
      'Engine over-temperature condition',
      'Stop safely, switch off the engine and seek assistance. Do not open a hot cooling system.',
      FaultSeverity.severe,
    ),
    'P0300': DtcDefinition(
      'P0300',
      'Random or multiple cylinder misfire detected',
      'If the engine light flashes or the vehicle runs roughly, stop safely and seek assistance.',
      FaultSeverity.warning,
    ),
    'P0301': DtcDefinition(
      'P0301',
      'Cylinder 1 misfire detected',
      'Arrange inspection. Stop safely if the engine light flashes or the vehicle runs roughly.',
      FaultSeverity.warning,
    ),
    'P0302': DtcDefinition(
      'P0302',
      'Cylinder 2 misfire detected',
      'Arrange inspection. Stop safely if the engine light flashes or the vehicle runs roughly.',
      FaultSeverity.warning,
    ),
    'P0303': DtcDefinition(
      'P0303',
      'Cylinder 3 misfire detected',
      'Arrange inspection. Stop safely if the engine light flashes or the vehicle runs roughly.',
      FaultSeverity.warning,
    ),
    'P0304': DtcDefinition(
      'P0304',
      'Cylinder 4 misfire detected',
      'Arrange inspection. Stop safely if the engine light flashes or the vehicle runs roughly.',
      FaultSeverity.warning,
    ),
    'P0420': DtcDefinition(
      'P0420',
      'Catalyst efficiency below threshold (bank 1)',
      'Arrange an emissions-system diagnosis.',
      FaultSeverity.warning,
    ),
    'P0440': DtcDefinition(
      'P0440',
      'Evaporative emission control system',
      'Check the fuel cap and arrange inspection if the warning remains.',
      FaultSeverity.warning,
    ),
    'P0455': DtcDefinition(
      'P0455',
      'Evaporative emission system large leak detected',
      'Check the fuel cap and arrange an inspection.',
      FaultSeverity.warning,
    ),
    'P0500': DtcDefinition(
      'P0500',
      'Vehicle speed sensor circuit',
      'Arrange inspection; speed-dependent functions may be affected.',
      FaultSeverity.warning,
    ),
    'P0524': DtcDefinition(
      'P0524',
      'Engine oil pressure too low',
      'Stop safely and switch off the engine. Seek assistance before driving further.',
      FaultSeverity.severe,
    ),
    'P0562': DtcDefinition(
      'P0562',
      'System voltage low',
      'Arrange inspection of the battery and charging system.',
      FaultSeverity.warning,
    ),
    'P0700': DtcDefinition(
      'P0700',
      'Transmission control system requests warning',
      'Arrange a transmission-system diagnosis; manufacturer-specific codes may be needed.',
      FaultSeverity.warning,
    ),
    'U0100': DtcDefinition(
      'U0100',
      'Lost communication with engine control module',
      'Arrange inspection of vehicle power and communication circuits.',
      FaultSeverity.warning,
    ),
  };
  static DtcDefinition lookup(String code) {
    final normalized = code.trim().toUpperCase();
    return _reference[normalized] ??
        _definitions[normalized] ??
        DtcDefinition(
          normalized,
          'Description not available in the local reference',
          'Unknown fault: severity and driving safety are undetermined. Seek vehicle-specific workshop guidance.',
          FaultSeverity.information,
          manufacturerSpecific:
              normalized.length == 5 &&
              (normalized[1] == '1' ||
                  ('BCU'.contains(normalized[0]) && normalized[1] == '2') ||
                  (normalized.compareTo('P3000') >= 0 &&
                      normalized.compareTo('P3399') <= 0)),
          source: 'No matching local reference',
        );
  }

  static bool isValidCode(String code) =>
      RegExp(r'^[PBCU][0-3][0-9A-F]{3}$').hasMatch(code.trim().toUpperCase());
}
