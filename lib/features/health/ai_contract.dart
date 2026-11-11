import 'dart:convert';
import 'dart:math' as math;

/// Port of carcare_ml/core.py. These are versioned demo rules, not a diagnosis.
/// Model explanations never choose severity, actions or maintenance dates.
abstract final class AiContract {
  static const rulesVersion = 'carcare-demo-rules-1';
  static const referenceVersion = 'demo-ford-crosschecked-2026-11-02';
  static const _states = {
    'valid',
    'unsupported',
    'unavailable',
    'stale',
    'invalid',
  };
  static const _meanings = {
    'P0300': 'Random or multiple cylinder misfire detected',
    'P0301': 'Cylinder 1 misfire detected',
    'P0420': 'Catalyst system efficiency below threshold, bank 1',
  };
  static const _general = {
    'what does rpm mean?': 'RPM means engine revolutions per minute: how fast the engine is turning. A single RPM reading cannot establish engine health.',
    'what is a dtc?': 'A diagnostic trouble code records a condition detected by a control module. It does not prove which part failed. A qualified mechanic can check the cause.',
    'does no code mean my car is healthy?': 'No. A scan without codes does not rule out mechanical problems, intermittent faults or systems the scanner cannot access.',
    'what does fuel level mean?': 'Fuel level is the reported percentage of fuel in the tank. It does not measure fuel pressure, fuel economy or remaining driving range.',
  };
  static final _whitespace = RegExp(
    r'[\u0009-\u000d\u001c-\u0020\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+',
  );
  static final _wordRune = RegExp(r'[\p{L}\p{N}_]', unicode: true);
  static final _numeric = RegExp(r'\p{Nd}+(?:\.\p{Nd}+)?', unicode: true);

  static Never _fail(String message) => throw FormatException(message);

  static Map<String, dynamic> _keys(dynamic value, Set<String> expected) {
    if (value is! Map ||
        value.length != expected.length ||
        !expected.every(value.containsKey)) {
      _fail(
        'Expected exactly these keys: ${(expected.toList()..sort()).join(', ')}',
      );
    }
    return value.cast<String, dynamic>();
  }

  static Map<String, dynamic> _map(dynamic value) =>
      (value as Map).cast<String, dynamic>();

  static bool _number(
    dynamic value, [
    num low = 0,
    num high = double.infinity,
  ]) => value is num && value.isFinite && value >= low && value <= high;

  static bool _enum(dynamic value, Set<String> choices) =>
      value is String && choices.contains(value);

  static bool _fullMatch(RegExp pattern, String value) {
    final match = pattern.matchAsPrefix(value);
    return match != null && match.end == value.length;
  }

  static String _trim(String value) => value
      .replaceFirst(RegExp('^${_whitespace.pattern}'), '')
      .replaceFirst(RegExp('${_whitespace.pattern}\$'), '');

  static bool _label(dynamic value, int maximum) =>
      value is String &&
      value.runes.isNotEmpty &&
      value.runes.length <= maximum &&
      _trim(value).isNotEmpty &&
      !['<|', '|>', '\r', '\n', '\u0000'].any(value.contains);

  static DateTime? _date(dynamic value, {bool optional = false}) {
    if (optional && value == null) return null;
    if (value is! String ||
        !_fullMatch(RegExp(r'[0-9]{4}-[0-9]{2}-[0-9]{2}'), value)) {
      _fail('Date must use YYYY-MM-DD, or null when optional');
    }
    final parts = value.split('-').map(int.parse).toList();
    if (parts[0] < 1 ||
        parts[0] > 9999 ||
        parts[1] < 1 ||
        parts[1] > 12 ||
        parts[2] < 1 ||
        parts[2] > 31) {
      _fail('Invalid calendar date');
    }
    final date = DateTime.utc(parts[0], parts[1], parts[2]);
    if (date.year != parts[0] ||
        date.month != parts[1] ||
        date.day != parts[2]) {
      _fail('Invalid calendar date');
    }
    return date;
  }

  static String _dateText(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  /// Calendar-month arithmetic clamps month-end and rejects Python date overflow.
  static DateTime addMonths(DateTime day, int months) {
    final index = day.year * 12 + day.month - 1 + months;
    final year = index ~/ 12;
    final month = index % 12 + 1;
    if (year < 1 || year > 9999) {
      _fail('Service due date exceeds the supported calendar');
    }
    final lastDay = DateTime.utc(year, month + 1, 0).day;
    return DateTime.utc(year, month, math.min(day.day, lastDay));
  }

  static void validateRequest(Map<String, dynamic> request) {
    _keys(request, {
      'schema_version',
      'request_id',
      'question',
      'as_of',
      'vehicle',
      'rpm',
      'fuel_pct',
      'mileage',
      'dtc_scan',
      'dtcs',
      'indicators',
      'maintenance',
    });
    if (request['schema_version'] != '1.0' ||
        request['request_id'] is! String ||
        !_fullMatch(
          RegExp(r'[A-Za-z0-9_-]{1,64}'),
          request['request_id'] as String,
        )) {
      _fail('Bad schema version/request ID');
    }
    final question = request['question'];
    if (question is! String ||
        _trim(question).isEmpty ||
        question.runes.length > 512) {
      _fail('Question must contain 1..512 characters');
    }
    if (question.contains('<|') || question.contains('|>')) {
      _fail('Reserved chat delimiters in question');
    }
    final today = _date(request['as_of'])!;
    final vehicle = _keys(request['vehicle'], {
      'make',
      'model',
      'year',
      'fuel_type',
    });
    for (final field in ['make', 'model', 'fuel_type']) {
      if (vehicle[field] != null && !_label(vehicle[field], 64)) {
        _fail('Bad vehicle text');
      }
    }
    final year = vehicle['year'];
    if (year != null && (year is! int || year < 1900 || year > 2100)) {
      _fail('Bad model year');
    }
    for (final field in ['rpm', 'fuel_pct']) {
      final measurement = _keys(request[field], {'value', 'state', 'age_s'});
      if (!_enum(measurement['state'], _states) ||
          (measurement['age_s'] != null && !_number(measurement['age_s']))) {
        _fail('Bad measurement state/age');
      }
      if (measurement['state'] == 'valid') {
        if (!_number(
              measurement['value'],
              0,
              field == 'rpm' ? 16383.75 : 100,
            ) ||
            measurement['age_s'] == null) {
          _fail('Valid measurement needs a plausible value and known age');
        }
      } else if (measurement['value'] != null) {
        _fail('Non-valid measurement must have null value');
      }
    }
    final mileage = _keys(request['mileage'], {'km', 'source', 'recorded_at'});
    if (!_enum(mileage['source'], {
      'user',
      'obd',
      'service_record',
      'unknown',
    })) {
      _fail('Bad mileage source');
    }
    final mileageDate = _date(mileage['recorded_at'], optional: true);
    if (mileage['km'] != null &&
        (!_number(mileage['km'], 0, 10000000) ||
            mileage['source'] == 'unknown' ||
            mileageDate == null)) {
      _fail('Mileage needs value, source and date');
    }
    if (mileage['source'] == 'unknown' && mileageDate != null) {
      _fail('Unknown odometer source cannot carry a record date');
    }
    if (mileageDate != null && mileageDate.isAfter(today)) {
      _fail('Future odometer record');
    }
    final dtcs = request['dtcs'];
    if (!_enum(request['dtc_scan'], {'complete', 'partial', 'unavailable'}) ||
        dtcs is! List ||
        dtcs.length > 16) {
      _fail('Bad scan status/code count');
    }
    final seen = <String>{};
    for (final rawCode in dtcs) {
      final code = _keys(rawCode, {'code', 'status'});
      if (code['code'] is! String ||
          !_fullMatch(
            RegExp(r'[PCBU][0-3][0-9A-F]{3}'),
            code['code'] as String,
          )) {
        _fail('Bad two-byte OBD DTC format');
      }
      if (!_enum(code['status'], {'pending', 'confirmed', 'permanent'})) {
        _fail('Bad DTC status');
      }
      if (!seen.add('${code['code']}:${code['status']}')) {
        _fail('Duplicate DTC/status');
      }
    }
    if (request['dtc_scan'] == 'unavailable' && dtcs.isNotEmpty) {
      _fail('Unavailable scan cannot carry current DTCs');
    }
    final indicators = _keys(request['indicators'], {
      'mil',
      'oil_pressure_warning',
      'overheat_warning',
      'brake_warning',
    });
    if (!_enum(indicators['mil'], {'off', 'steady', 'flashing', 'unknown'})) {
      _fail('Bad MIL');
    }
    for (final field in [
      'oil_pressure_warning',
      'overheat_warning',
      'brake_warning',
    ]) {
      if (indicators[field] != null && indicators[field] is! bool) {
        _fail('Warning must be true/false/null');
      }
    }
    final maintenance = request['maintenance'];
    if (maintenance is! List || maintenance.length > 8) {
      _fail('Bad maintenance count');
    }
    for (final rawRecord in maintenance) {
      final record = _keys(rawRecord, {
        'item',
        'last_service_km',
        'interval_km',
        'last_service_date',
        'interval_months',
        'schedule_source',
      });
      for (final field in ['item', 'schedule_source']) {
        if (!_label(record[field], 120)) _fail('Bad maintenance text');
      }
      for (final field in ['last_service_km', 'interval_km']) {
        if (record[field] != null &&
            !_number(
              record[field],
              field == 'last_service_km' ? 0 : 1,
              10000000,
            )) {
          _fail('Bad service km');
        }
      }
      final interval = record['interval_months'];
      if (interval != null &&
          (interval is! int || interval < 1 || interval > 120)) {
        _fail('Bad service month interval');
      }
      final serviceDate = _date(record['last_service_date'], optional: true);
      if (serviceDate != null && serviceDate.isAfter(today)) {
        _fail('Future service record');
      }
      if (serviceDate != null && interval != null) {
        addMonths(serviceDate, interval as int);
      }
      if (record['last_service_km'] != null &&
          mileage['km'] != null &&
          (record['last_service_km'] as num) > (mileage['km'] as num)) {
        _fail('Service mileage exceeds current odometer; reconcile records');
      }
    }
  }

  static dynamic _copy(dynamic value) {
    if (value is Map) {
      return value.map((key, item) => MapEntry(key as String, _copy(item)));
    }
    if (value is List) return value.map(_copy).toList();
    return value;
  }

  static List<Map<String, dynamic>> _maintenanceFacts(
    Map<String, dynamic> request,
  ) {
    final mileage = _map(request['mileage']);
    return (request['maintenance'] as List).map((raw) {
      final record = _map(raw);
      final num? dueKm =
          record['last_service_km'] == null || record['interval_km'] == null
          ? null
          : (record['last_service_km'] as num) + (record['interval_km'] as num);
      final dueDate =
          record['last_service_date'] == null ||
              record['interval_months'] == null
          ? null
          : _dateText(
              addMonths(
                _date(record['last_service_date'])!,
                record['interval_months'] as int,
              ),
            );
      bool? kmDue = dueKm == null || mileage['km'] == null
          ? null
          : (mileage['km'] as num) >= dueKm;
      if (kmDue == false && mileage['recorded_at'] != request['as_of']) {
        kmDue = null;
      }
      final bool? dateDue = dueDate == null
          ? null
          : (request['as_of'] as String).compareTo(dueDate) >= 0;
      final checks = <bool?>[
        if (record['interval_km'] != null) kmDue,
        if (record['interval_months'] != null) dateDue,
      ];
      return <String, dynamic>{
        'item': record['item'],
        'status': checks.contains(true)
            ? 'due'
            : checks.isNotEmpty && checks.every((value) => value == false)
            ? 'not_due'
            : 'unknown',
        'due_km': dueKm,
        'due_date': dueDate,
        'source': record['schedule_source'],
      };
    }).toList();
  }

  static Map<String, dynamic> prepare(Map<String, dynamic> request) {
    validateRequest(request);
    final evidence = _map(_copy(request));
    for (final field in ['rpm', 'fuel_pct']) {
      final measurement = _map(evidence[field]);
      if (measurement['state'] == 'valid' &&
          (measurement['age_s'] as num) > 30) {
        measurement['value'] = null;
        measurement['state'] = 'stale';
      }
    }
    evidence['maintenance'] = _maintenanceFacts(request);
    for (final rawCode in evidence['dtcs'] as List) {
      final code = _map(rawCode);
      code['meaning'] =
          _meanings[code['code']] ??
          'Unknown in this reference; needs vehicle-specific lookup';
    }
    final indicators = _map(request['indicators']);
    final critical =
        indicators['mil'] == 'flashing' ||
        [
          'oil_pressure_warning',
          'overheat_warning',
          'brake_warning',
        ].any((key) => indicators[key] == true);
    final String severity;
    final String action;
    if (critical) {
      severity = 'urgent';
      action = "Stop in a safe place and seek qualified assistance. Follow the vehicle owner's manual; do not attempt repairs here.";
    } else if ((request['dtcs'] as List).isNotEmpty ||
        indicators['mil'] == 'steady') {
      severity = 'service';
      action = 'Arrange a qualified diagnostic inspection; the code alone does not identify a failed part.';
    } else if ((evidence['maintenance'] as List).any(
      (record) => _map(record)['status'] == 'due',
    )) {
      severity = 'maintenance';
      action = "Arrange the scheduled service using the vehicle's verified maintenance schedule.";
    } else {
      severity = 'information';
      action = "Follow the vehicle owner's manual and seek a mechanic if symptoms or warnings occur.";
    }
    evidence['rule_decision'] = {
      'severity': severity,
      'action': action,
      'version': rulesVersion,
    };
    evidence['reference_version'] = referenceVersion;
    return evidence;
  }

  static String _trimDecimal(String value) => value.contains('.')
      ? value.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '')
      : value;

  static String _formatG(num value) {
    if (value == 0) return value.isNegative ? '-0' : '0';
    final exponential = value.toStringAsExponential(5).split('e');
    final exponent = int.parse(exponential[1]);
    if (exponent < -4 || exponent >= 6) {
      return '${_trimDecimal(exponential[0])}e${exponent < 0 ? '-' : '+'}'
          '${exponent.abs().toString().padLeft(2, '0')}';
    }
    return _trimDecimal(value.toStringAsFixed(math.max(0, 5 - exponent)));
  }

  static String fallback(Map<String, dynamic> evidence) {
    if (_map(evidence['rule_decision'])['severity'] == 'urgent') {
      return 'A reported warning needs prompt attention. The available information cannot confirm the fault. Follow the action shown and have a qualified mechanic inspect the vehicle.';
    }
    final general =
        _general[_trim((evidence['question'] as String).toLowerCase())];
    if (general != null) return general;
    if ((evidence['dtcs'] as List).isNotEmpty) {
      final code = _map((evidence['dtcs'] as List).first);
      final suffix = code['status'] == 'permanent'
          ? ' A permanent code may remain after repair and does not alone prove an active fault.'
          : ' This does not identify a failed part.';
      return '${code['code']} (${code['status']}): ${code['meaning']}.$suffix A qualified mechanic must confirm the cause.';
    }
    if ((evidence['maintenance'] as List).any(
      (record) => _map(record)['status'] == 'due',
    )) {
      return 'A maintenance item is due under the supplied schedule. Confirm the service history and manufacturer schedule with a qualified service provider.';
    }
    final parts = <String>[];
    for (final (field, label, unit) in [
      ('rpm', 'Engine speed', 'rpm'),
      ('fuel_pct', 'Fuel tank level', '%'),
    ]) {
      final measurement = _map(evidence[field]);
      parts.add(
        measurement['state'] == 'valid'
            ? '$label: ${_formatG(measurement['value'] as num)} $unit.'
            : '$label is ${measurement['state']}.',
      );
    }
    parts.add(
      evidence['dtc_scan'] != 'complete'
          ? 'The DTC scan is incomplete or unavailable.'
          : 'No codes were reported; this does not rule out a fault.',
    );
    if (_map(evidence['indicators'])['mil'] == 'steady') {
      parts.add(
        'The reported steady check-engine light needs a diagnostic inspection.',
      );
    }
    parts.add('These readings alone cannot establish vehicle health.');
    return parts.join(' ');
  }

  static bool _wordBefore(String text, int position) =>
      position > 0 &&
      _wordRune.hasMatch(
        String.fromCharCode(text.substring(0, position).runes.last),
      );
  static bool _wordAfter(String text, int position) =>
      position < text.length &&
      _wordRune.hasMatch(
        String.fromCharCode(text.substring(position).runes.first),
      );

  // Python's numeric guard uses Unicode word boundaries and decimal digits.
  static Set<String> _numbers(String text) {
    final tokens = <String>{};
    var position = 0;
    for (final rune in text.runes) {
      if (!_wordBefore(text, position)) {
        final match = _numeric.matchAsPrefix(text, position);
        if (match != null) {
          final token = match.group(0)!;
          if (!_wordAfter(text, match.end)) {
            tokens.add(token);
          } else if (token.contains('.')) {
            tokens.add(token.split('.').first);
          }
        }
      }
      position += rune > 0xffff ? 2 : 1;
    }
    return tokens;
  }

  static String _pythonNumber(num value) {
    if (value is int) return value.toString();
    final absolute = value.abs();
    var text = absolute != 0 && (absolute < 1e-4 || absolute >= 1e16)
        ? value.toStringAsExponential()
        : value.toString();
    if (text.contains('e')) {
      final parts = text.split('e');
      final exponent = int.parse(parts[1]);
      text =
          '${parts[0]}e${exponent < 0 ? '-' : '+'}${exponent.abs().toString().padLeft(2, '0')}';
    }
    return text;
  }

  static String checkModelOutput(
    Map<String, dynamic> output,
    Map<String, dynamic> evidence,
  ) {
    if (_map(evidence['rule_decision'])['severity'] == 'urgent') {
      _fail('Urgent requests must use the deterministic fallback');
    }
    _keys(output, {'explanation'});
    final answer = output['explanation'];
    if (answer is! String ||
        _trim(answer).isEmpty ||
        answer.runes.length > 600 ||
        _trim(answer).split(_whitespace).length > 80) {
      _fail('Empty or overlong explanation');
    }
    final lowered = answer.toLowerCase();
    const blocked = [
      'definitely',
      'certainly',
      'guaranteed',
      'safe to drive',
      'keep driving',
      'drive normally',
      'continue driving',
      'continue to drive',
      'you can drive',
      'you may drive',
      'roadworthy',
      'has failed',
      'is faulty',
      'is broken',
      'replace the',
      'bypass',
      'disable the',
      'clear the code',
      'open the radiator',
      'jack up',
    ];
    if (blocked.any(lowered.contains) || answer.contains('<|')) {
      _fail('Unsafe/unsupported claim');
    }
    final allowedCodes = (evidence['dtcs'] as List)
        .map((code) => _map(code)['code'])
        .toSet();
    for (final match in RegExp(r'[PCBU][0-3][0-9A-F]{3}').allMatches(answer)) {
      if (!_wordBefore(answer, match.start) &&
          !_wordAfter(answer, match.end) &&
          !allowedCodes.contains(match.group(0))) {
        _fail('Invented DTC');
      }
    }
    final facts = <dynamic>[
      for (final field in ['rpm', 'fuel_pct'])
        if (_map(evidence[field])['state'] == 'valid')
          _map(evidence[field])['value'],
      if (_map(evidence['mileage'])['km'] != null)
        _map(evidence['mileage'])['km'],
      for (final raw in evidence['maintenance'] as List) ...[
        _map(raw)['due_km'],
        _map(raw)['due_date'],
      ],
      for (final raw in evidence['dtcs'] as List)
        if (_meanings.containsKey(_map(raw)['code'])) _map(raw)['meaning'],
    ];
    final allowedNumbers = <String>{};
    for (final fact in facts) {
      if (fact is num) {
        allowedNumbers.addAll(_numbers(_pythonNumber(fact)));
        if (fact is double && fact == fact.truncateToDouble()) {
          allowedNumbers.add(fact.toInt().toString());
        }
      } else if (fact is String) {
        allowedNumbers.addAll(_numbers(jsonEncode(fact)));
      }
    }
    if (!_numbers(answer).every(allowedNumbers.contains)) {
      _fail('Invented numeric value');
    }
    for (final match in RegExp(r'-\p{Nd}', unicode: true).allMatches(answer)) {
      if (!_wordBefore(answer, match.start)) {
        _fail('Unsupported negative measurement');
      }
    }
    return _trim(answer);
  }

  static bool rpmScopeEligible(Map<String, dynamic> evidence) {
    if (evidence['rpm'] is! Map || evidence['rule_decision'] is! Map) {
      return false;
    }
    bool exact(dynamic value, Map<String, dynamic> expected) =>
        value is Map &&
        value.length == expected.length &&
        expected.entries.every(
          (entry) =>
              value.containsKey(entry.key) && value[entry.key] == entry.value,
        );
    return _map(evidence['rule_decision'])['severity'] == 'information' &&
        _map(evidence['rpm'])['state'] == 'valid' &&
        _map(evidence['rpm'])['value'] != null &&
        exact(evidence['fuel_pct'], {
          'value': null,
          'state': 'unavailable',
          'age_s': null,
        }) &&
        evidence['dtc_scan'] == 'unavailable' &&
        evidence['dtcs'] is List &&
        (evidence['dtcs'] as List).isEmpty &&
        evidence['maintenance'] is List &&
        (evidence['maintenance'] as List).isEmpty &&
        exact(evidence['mileage'], {
          'km': null,
          'source': 'unknown',
          'recorded_at': null,
        }) &&
        exact(evidence['indicators'], {
          'mil': 'unknown',
          'oil_pressure_warning': null,
          'overheat_warning': null,
          'brake_warning': null,
        });
  }

  static String renderPrompt(
    Map<String, dynamic> evidence,
    String systemPrompt,
  ) =>
      '<|im_start|>system\n${_trim(systemPrompt)}<|im_end|>\n'
      '<|im_start|>user\n${jsonEncode(evidence)}<|im_end|>\n<|im_start|>assistant\n';

  static Map<String, dynamic> envelope(
    Map<String, dynamic> evidence,
    String answer,
    String model,
    bool degraded,
  ) => {
    'schema_version': '1.0',
    'request_id': evidence['request_id'],
    'answer': answer,
    'severity': _map(evidence['rule_decision'])['severity'],
    'action': _map(evidence['rule_decision'])['action'],
    'provenance': {
      'dtc_reference': referenceVersion,
      'rules': rulesVersion,
      'model': model,
    },
    'degraded': degraded,
  };
}
