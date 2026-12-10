import '../diagnostics/dtc_catalog.dart';
import 'ollama_runtime.dart';
import 'vehicle_context.dart';

class HealthNarrativeReading {
  const HealthNarrativeReading(this.value, this.state, [this.recordedAt]);
  final double? value;
  final String state;
  final DateTime? recordedAt;
  bool get usable =>
      value != null && !{'unsupported', 'missing', 'invalid'}.contains(state);
}

/// Facts supplied to the presentation layer. A manual prompt is never telemetry.
class HealthNarrativeFacts {
  const HealthNarrativeFacts({
    required this.vehicle,
    required this.rpm,
    required this.fuel,
    required this.codes,
    this.mileage,
    this.estimatedMileage = false,
    this.manualInput = false,
    this.scanMissing = false,
    this.urgent = false,
    this.maintenanceDue = false,
  });
  final String vehicle;
  final HealthNarrativeReading rpm;
  final HealthNarrativeReading fuel;
  final List<String> codes;
  final double? mileage;
  final bool estimatedMileage;
  final bool manualInput;
  final bool scanMissing;
  final bool urgent;
  final bool maintenanceDue;

  factory HealthNarrativeFacts.fromContext(VehicleHealthContext context) {
    HealthNarrativeReading reading(String key) {
      final data = context.data[key] as Map;
      return HealthNarrativeReading(
        (data['value'] as num?)?.toDouble(),
        data['state'] as String,
        DateTime.tryParse(data['recorded_at'] as String? ?? ''),
      );
    }

    final scan = context.data['dtc_scan'] as Map;
    final vehicleLabel = VehicleContextBuilder.safeLabel(
      '${context.vehicle.make} ${context.vehicle.model}',
      max: 80,
    );
    return HealthNarrativeFacts(
      vehicle: vehicleLabel.isEmpty ? 'Selected vehicle' : vehicleLabel,
      rpm: reading('rpm'),
      fuel: reading('fuel'),
      codes: List<String>.from(scan['codes'] as List),
      mileage: context.vehicle.estimatedOdometerKm,
      estimatedMileage: context.vehicle.mileageEstimated,
      scanMissing: scan['state'] == 'missing',
      urgent: context.data['urgent_warning_reported'] == true,
      maintenanceDue: (context.data['maintenance'] as List).isNotEmpty,
    );
  }
}

/// Short, reviewed sentences; generated diagnoses cannot enter this response.
abstract final class HealthNarrative {
  static String number(double value) => value == value.truncateToDouble()
      ? value.toInt().toString()
      : value.toString();

  static String render(HealthNarrativeFacts facts) {
    final paragraphs = <String>[];
    if (facts.urgent) {
      paragraphs.add(
        'Monitoring reported a serious warning. Stop in a safe place and seek qualified assistance. Follow the vehicle warning instructions.',
      );
    }
    final codes = facts.codes.where(DtcCatalog.isValidCode).toSet().toList();
    if (codes.isNotEmpty) {
      final meanings = <String>[];
      for (final code in codes.take(2)) {
        final definition = DtcCatalog.lookup(code);
        if (definition.description ==
            'Description not available in the local reference') {
          meanings.add(
            '${facts.manualInput ? 'The supplied data reports' : 'A recorded scan reports'} $code. Its meaning is not available in the local reference.',
          );
          continue;
        }
        final meaning = switch (code) {
          'P0300' => 'a misfire detected in one or more cylinders',
          'P0301' => 'a misfire detected in cylinder 1',
          'P0302' => 'a misfire detected in cylinder 2',
          'P0303' => 'a misfire detected in cylinder 3',
          'P0304' => 'a misfire detected in cylinder 4',
          _ =>
            definition.description[0].toLowerCase() +
                definition.description.substring(1),
        };
        meanings.add(
          '${facts.manualInput ? 'The supplied data reports' : 'A recorded scan reports'} $code, indicating $meaning.',
        );
      }
      if (!facts.manualInput) meanings.add('Its current status is unknown.');
      if (codes.length > 2) {
        meanings.add('More codes are available in the recorded details.');
      }
      paragraphs.add(meanings.join(' '));
    }
    final measurements = <String>[];
    if (facts.rpm.usable && facts.fuel.usable) {
      measurements.add(
        '${facts.manualInput ? 'The reported RPM is' : 'The recorded RPM is'} ${number(facts.rpm.value!)} and the fuel level is ${number(facts.fuel.value!)}%.',
      );
    } else {
      measurements.add(
        facts.rpm.usable
            ? 'The ${facts.manualInput ? 'reported' : 'recorded'} engine speed is ${number(facts.rpm.value!)} rpm.'
            : 'Engine-speed data is ${_state(facts.rpm.state)}.',
      );
      measurements.add(
        facts.fuel.usable
            ? 'The ${facts.manualInput ? 'reported' : 'recorded'} fuel level is ${number(facts.fuel.value!)}%.'
            : 'Fuel-level data is ${_state(facts.fuel.state)}.',
      );
    }
    if (facts.mileage != null) {
      measurements.add(
        'The ${facts.manualInput ? 'supplied' : 'recorded'} mileage is ${facts.estimatedMileage ? 'an estimate of ' : ''}${number(facts.mileage!)} km.',
      );
    }
    measurements.add(
      'These readings alone do not establish whether the vehicle is healthy.',
    );
    paragraphs.add(measurements.join(' '));
    final limits = <String>[];
    if (facts.rpm.state == 'stale' || facts.fuel.state == 'stale') {
      limits.add(
        'Some readings are old; they do not describe the vehicle now.',
      );
    }
    if (facts.manualInput) {
      limits.add(
        'This is an explanation of manually supplied data, not a live scanner assessment.',
      );
      if ((facts.rpm.usable && facts.rpm.recordedAt == null) ||
          (facts.fuel.usable && facts.fuel.recordedAt == null)) {
        limits.add('Reading timestamps were not supplied.');
      }
    }
    if (codes.isEmpty) {
      limits.add(
        facts.scanMissing
            ? 'A DTC scan is missing, so faults cannot be ruled out.'
            : 'A scan without reported codes does not rule out a fault.',
      );
    }
    if (limits.isNotEmpty) paragraphs.add(limits.join(' '));
    if (!facts.urgent) {
      if (codes.any((code) => DtcCatalog.lookup(code).severe)) {
        paragraphs.add(
          'A qualified mechanic should promptly confirm the reported condition. If a serious warning is showing now, stop safely and seek assistance.',
        );
      } else if (codes.isNotEmpty) {
        final misfire = codes.any(
          (code) => const {
            'P0300',
            'P0301',
            'P0302',
            'P0303',
            'P0304',
          }.contains(code),
        );
        paragraphs.add(
          'A qualified mechanic should investigate the reported ${misfire ? 'misfire' : 'condition'} and identify its cause. A code alone does not identify a failed part.',
        );
      } else {
        paragraphs.add(
          'Follow the vehicle service schedule. If you notice symptoms or a warning light, ask a qualified mechanic to assess the vehicle.',
        );
      }
    }
    if (facts.maintenanceDue) {
      paragraphs.add(
        'Your saved schedule includes maintenance that is due or approaching its threshold. Confirm the service history with your service provider.',
      );
    }
    return paragraphs.join('\n\n');
  }

  static String _state(String state) => switch (state) {
    'unsupported' => 'unsupported by the scanner',
    'invalid' => 'invalid and cannot be interpreted',
    _ => 'missing',
  };
}

/// Accepts the user's bracket shorthand, but emits the verified Qwen ChatML
/// tokens. Only structured data is read; supplied assistant text is ignored.
abstract final class VehicleHealthPrompt {
  static const system =
      "You are CarCare's vehicle health assistant.\n"
      'Explain supplied vehicle data clearly.\n'
      'Never invent measurements or diagnoses.\n'
      'Keep responses brief and safety-conscious.';
  static const question = "Explain the vehicle's health.";

  static String fromContext(VehicleHealthContext context) {
    final facts = HealthNarrativeFacts.fromContext(context);
    String value(HealthNarrativeReading reading, String unit) =>
        reading.value == null
        ? 'unavailable'
        : '${HealthNarrative.number(reading.value!)}$unit';
    final body = [
      'Vehicle: ${facts.vehicle}',
      'RPM: ${value(facts.rpm, '')}',
      'Fuel: ${value(facts.fuel, '%')}',
      'Active DTCs: unknown',
      'Mileage: ${facts.mileage == null ? 'unavailable' : '${HealthNarrative.number(facts.mileage!)} km'}',
      'Recorded DTCs: ${facts.codes.isEmpty ? 'none' : facts.codes.join(', ')}',
      'RPM state: ${facts.rpm.state}',
      'Fuel state: ${facts.fuel.state}',
      'RPM timestamp: ${facts.rpm.recordedAt?.toUtc().toIso8601String() ?? 'unknown'}',
      'Fuel timestamp: ${facts.fuel.recordedAt?.toUtc().toIso8601String() ?? 'unknown'}',
      'Mileage source: ${facts.estimatedMileage ? 'estimated' : 'manual'}',
      'DTC scan: ${facts.scanMissing ? 'missing' : 'recorded'}',
      question,
    ].join('\n');
    return QwenChatTemplate.format([
      const LlmMessage('system', system),
      LlmMessage('user', body),
    ]);
  }

  static HealthNarrativeFacts parse(String input) {
    if (input.length > 8192) {
      throw const FormatException('Keep the prompt below 8192 characters.');
    }
    var remaining = input
        .replaceAll('\r\n', '\n')
        .replaceAll('[im_start]', '<|im_start|>')
        .replaceAll('[im_end]', '<|im_end|>')
        .trim();
    String message(String role) {
      final prefix = '<|im_start|>$role\n';
      if (!remaining.startsWith(prefix)) {
        throw const FormatException(
          'Use one system message, one user message and an optional assistant example.',
        );
      }
      final end = remaining.indexOf('<|im_end|>', prefix.length);
      if (end < 0) {
        throw const FormatException('Close each message with [im_end].');
      }
      final content = remaining.substring(prefix.length, end).trim();
      if (content.contains('<|') || content.contains('|>')) {
        throw const FormatException('Nested chat roles are not allowed.');
      }
      remaining = remaining.substring(end + '<|im_end|>'.length).trim();
      return content;
    }

    String normalized(String text) =>
        text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized(message('system')) != normalized(system)) {
      throw const FormatException(
        'Keep the supplied CarCare system instructions unchanged.',
      );
    }
    final user = message('user');
    if (remaining == '<|im_start|>assistant') {
      remaining = '';
    } else if (remaining.isNotEmpty) {
      message(
        'assistant',
      ); // An example answer is not a source of measurements.
    }
    if (remaining.isNotEmpty) {
      throw const FormatException(
        'Extra chat messages are not supported in this preview.',
      );
    }
    const keys = {
      'Vehicle',
      'RPM',
      'Fuel',
      'Active DTCs',
      'Mileage',
      'Recorded DTCs',
      'RPM state',
      'Fuel state',
      'RPM timestamp',
      'Fuel timestamp',
      'Mileage source',
      'DTC scan',
    };
    final fields = <String, String>{};
    var hasQuestion = false;
    for (final line
        in user
            .split('\n')
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)) {
      if (line == question && !hasQuestion) {
        hasQuestion = true;
        continue;
      }
      final colon = line.indexOf(':');
      if (colon < 1) {
        throw const FormatException(
          'Use labeled vehicle data and the provided health question only.',
        );
      }
      final key = line.substring(0, colon);
      if (!keys.contains(key) || fields.containsKey(key)) {
        throw const FormatException('Unknown or duplicate vehicle data field.');
      }
      fields[key] = line.substring(colon + 1).trim();
    }
    if (!hasQuestion ||
        !const {
          'Vehicle',
          'RPM',
          'Fuel',
          'Active DTCs',
          'Mileage',
        }.every(fields.containsKey)) {
      throw const FormatException(
        'Include Vehicle, RPM, Fuel, Active DTCs, Mileage and the health question.',
      );
    }
    final vehicle = fields['Vehicle']!;
    if (!RegExp(r'^[A-Za-z0-9 ._()/\-]{1,80}$').hasMatch(vehicle)) {
      throw const FormatException(
        'Use a short vehicle name without instructions or chat markers.',
      );
    }
    bool missing(String text) => const {
      'unknown',
      'unavailable',
      'missing',
    }.contains(text.toLowerCase());
    double? numeric(String text, String unit, double maximum, String label) {
      if (missing(text)) return null;
      final pattern = RegExp(
        '^([0-9]+(?:\\.[0-9]+)?)${unit.isEmpty ? '' : '\\s*${RegExp.escape(unit)}'}\$',
      );
      final match = pattern.firstMatch(text);
      final value = match == null ? null : double.tryParse(match[1]!);
      if (value == null || !value.isFinite || value < 0 || value > maximum) {
        throw FormatException('Enter a valid $label with the expected units.');
      }
      return value;
    }

    HealthNarrativeReading reading(String key, String unit, double maximum) {
      final value = numeric(fields[key]!, unit, maximum, key);
      final state =
          fields['$key state'] ?? (value == null ? 'missing' : 'manual');
      if (!const {
            'manual',
            'recorded',
            'stale',
            'unsupported',
            'missing',
            'invalid',
          }.contains(state) ||
          (value == null &&
              const {'manual', 'recorded', 'stale'}.contains(state)) ||
          (value != null && const {'missing', 'invalid'}.contains(state))) {
        throw const FormatException(
          'Reading values and availability states do not match.',
        );
      }
      final stamp = fields['$key timestamp'];
      final date = stamp == null || missing(stamp)
          ? null
          : DateTime.tryParse(stamp);
      if (stamp != null && !missing(stamp) && date == null) {
        throw const FormatException('Use an ISO timestamp or unknown.');
      }
      if (date != null && date.isAfter(DateTime.now())) {
        throw const FormatException(
          'Reading timestamps cannot be in the future.',
        );
      }
      return HealthNarrativeReading(value, state, date);
    }

    List<String> codes(String text) {
      if (text.toLowerCase() == 'none' || missing(text)) return [];
      final result = text
          .toUpperCase()
          .split(RegExp(r'[,\s]+'))
          .where((c) => c.isNotEmpty)
          .toSet()
          .toList();
      if (result.length > 12 ||
          result.any((code) => !DtcCatalog.isValidCode(code))) {
        throw const FormatException(
          'Supply at most 12 valid DTCs, none or unknown.',
        );
      }
      return result;
    }

    final source = fields['Mileage source'];
    if (source != null && !const {'manual', 'estimated'}.contains(source)) {
      throw const FormatException(
        'Mileage source must be manual or estimated.',
      );
    }
    final scan = fields['DTC scan'];
    if (scan != null && !const {'missing', 'recorded'}.contains(scan)) {
      throw const FormatException('DTC scan must be recorded or missing.');
    }
    final activeCodes = codes(fields['Active DTCs']!);
    final recordedCodes = codes(fields['Recorded DTCs'] ?? 'none');
    final allCodes = {...activeCodes, ...recordedCodes};
    if (allCodes.length > 12) {
      throw const FormatException('Supply at most 12 DTCs in total.');
    }
    return HealthNarrativeFacts(
      vehicle: vehicle,
      rpm: reading('RPM', '', 16383.75),
      fuel: reading('Fuel', '%', 100),
      mileage: numeric(fields['Mileage']!, 'km', 10000000, 'mileage'),
      codes: allCodes.toList(),
      manualInput: true,
      estimatedMileage: source == 'estimated',
      scanMissing:
          scan == 'missing' ||
          (missing(fields['Active DTCs']!) && fields['Recorded DTCs'] == null),
    );
  }
}
