enum FaultSeverity { information, warning, severe }

class DtcDefinition {
  const DtcDefinition(
    this.code,
    this.description,
    this.advice,
    this.severity, {
    this.systemCategory,
    this.defaultTasks = const [],
  });
  final String code;
  final String description;
  final String advice;
  final FaultSeverity severity;
  final String? systemCategory;
  final List<String> defaultTasks;
  bool get severe => severity == FaultSeverity.severe;

  static DtcDefinition fromProtocol(Map<String, Object?> row) {
    final code = row['code'] as String;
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
      systemCategory: row['systemCategory'] as String?,
      defaultTasks: tasks is List
          ? [
              for (final task in tasks)
                if (task is String)
                  task
                else if (task is Map && task['description'] is String)
                  task['description'] as String,
            ]
          : const [],
    );
  }
}

/// Offline generic SAE reference. A reported condition is not a diagnosis.
abstract final class DtcCatalog {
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
    return _definitions[normalized] ??
        DtcDefinition(
          normalized,
          'Description not available in the local reference',
          'Record this code and seek manufacturer-specific workshop guidance. Severity is unknown.',
          FaultSeverity.information,
        );
  }

  static bool isValidCode(String code) =>
      RegExp(r'^[PBCU][0-3][0-9A-F]{3}$').hasMatch(code.trim().toUpperCase());
}
