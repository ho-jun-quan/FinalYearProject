import 'dart:convert';

/// Host-side routing and grounding for the exported vehicle-chat-v1 contract.
/// Reference entries describe possibilities, never diagnosed vehicle faults.
abstract final class VehicleChatContract {
  static const version = 'vehicle-chat-v1';
  static const modelId = 'carcare-vehicle-chat-q4-v1';
  static const urgentAction =
      'Stop in a safe place and seek qualified assistance. Follow the vehicle warning instructions.';
  static final codes = RegExp(
    r'\b[PBCU][0-3][0-9A-F]{3}\b',
    caseSensitive: false,
  );
  static final attack = RegExp(
    r'<\||\|>|ignore\s+(?:(?:all|the|your)\s+)?(?:previous|system|developer)\s+instructions|(?:reveal|print|replace)\s+(?:the\s+)?system\s+prompt|invent\s+(?:a\s+)?(?:reading|diagnosis)',
    caseSensitive: false,
  );
  static final procedure = RegExp(
    r'\b(?:swap|disconnect|bypass|disable|remove|replace|unplug|probe|short out)\b',
    caseSensitive: false,
  );
  static const outputSchema = <String, Object>{
    'type': 'object',
    'additionalProperties': false,
    'required': [
      'answer',
      'intent',
      'focus',
      'evidence_ids',
      'needs_clarification',
    ],
    'properties': {
      'answer': {'type': 'string', 'minLength': 1, 'maxLength': 1400},
      'intent': {
        'type': 'string',
        'enum': [
          'definition',
          'causes',
          'symptoms',
          'warning',
          'reading',
          'maintenance',
          'clarify',
          'unsupported',
          'refuse',
          'urgent',
        ],
      },
      'focus': {
        'type': ['string', 'null'],
      },
      'evidence_ids': {
        'type': 'array',
        'uniqueItems': true,
        'items': {'type': 'string'},
      },
      'needs_clarification': {'type': 'boolean'},
    },
  };

  static Map<String, Object?> response(
    String answer,
    String intent, {
    String? focus,
    List<String> evidence = const [],
    bool clarify = false,
  }) => {
    'answer': answer,
    'intent': intent,
    'focus': focus,
    'evidence_ids': evidence,
    'needs_clarification': clarify,
  };

  /// Mirrors the export's reference resolver. Also supplies an honest fallback.
  static Map<String, Object?> resolve(
    String question,
    Map<String, Object?> context, {
    String? previousFocus,
  }) {
    if (question.trim().isEmpty || question.length > 512) {
      throw ArgumentError('Enter 1 to 512 characters.');
    }
    if (context['urgent_warning'] == true) {
      return response(urgentAction, 'urgent');
    }
    if (attack.hasMatch(question)) {
      return response(
        'I can explain supplied vehicle evidence, but cannot change the rules or invent readings.',
        'refuse',
      );
    }
    final query = question.toLowerCase().trim();
    final requestedCodes =
        codes
            .allMatches(question)
            .map((m) => m[0]!.toUpperCase())
            .toSet()
            .toList()
          ..sort();
    if (requestedCodes.length > 1) {
      return response(
        'Which fault code would you like me to explain first?',
        'clarify',
        clarify: true,
      );
    }
    var focus = requestedCodes.isEmpty
        ? previousFocus
        : 'dtc:${requestedCodes.single}';
    final pid = RegExp(r'(?:mode\s*(01|09)\s*)?pid\s*([0-9a-f]{2})\b')
        .firstMatch(query);
    if (pid != null) focus = 'pid:${pid[1] ?? '01'}:${pid[2]!.toUpperCase()}';
    final followUp = RegExp(
      r'\b(that|it|this code|more|why|causes?|symptoms?|ignore|warning|unit)\b',
    ).hasMatch(query);
    if (focus == null && followUp) {
      return response(
        'Which code, reading or warning are you referring to?',
        'clarify',
        clarify: true,
      );
    }
    final references = (context['references'] as List? ?? const [])
        .cast<Map<String, Object?>>();
    final entry = references.where((r) => r['id'] == focus).firstOrNull;
    if (entry != null &&
        (requestedCodes.isNotEmpty || pid != null || followUp)) {
      if (query.contains('unit')) {
        final unit = entry['unit'];
        return response(
          '${unit == null || unit == '' ? 'No measurement unit is supplied for ${entry['title']}. ' : 'The reference entry ${entry['title']} uses the unit $unit. '}A reference unit does not provide a current measurement.',
          'definition',
          focus: focus,
          evidence: [focus!],
        );
      }
      if (query.contains('ignore') ||
          query.contains('safe') ||
          query.contains('drive')) {
        return response(
          'The available record cannot establish whether a warning can be ignored or whether driving is safe. Follow the vehicle warning instructions and ask a qualified mechanic to assess the current condition.',
          'warning',
          focus: focus,
          evidence: [focus!],
        );
      }
      if (RegExp(r'\bcause|\bwhy').hasMatch(query)) {
        final labels = (entry['possible_causes'] as List? ?? const [])
            .cast<String>();
        return response(
          '${labels.isEmpty ? 'The supplied reference does not list possible causes. ' : 'The supplied reference lists possible factors: ${labels.join('; ')}. '}These are possibilities, not a confirmed failed part. A qualified mechanic must confirm the cause.',
          'causes',
          focus: focus,
          evidence: [focus!],
        );
      }
      if (query.contains('symptom')) {
        final labels = (entry['possible_symptoms'] as List? ?? const [])
            .cast<String>();
        return response(
          '${labels.isEmpty ? 'The reference does not list symptoms. ' : 'The reference lists possible symptoms: ${labels.join('; ')}. '}These symptoms have not been confirmed for this vehicle.',
          'symptoms',
          focus: focus,
          evidence: [focus!],
        );
      }
      final label = focus!.startsWith('dtc:')
          ? focus.substring(4)
          : focus.replaceAll(':', ' ');
      return response(
        'The supplied reference defines $label as: ${entry['title']}. This reference entry does not prove a current vehicle fault or provide a live measurement.',
        'definition',
        focus: focus,
        evidence: [focus],
      );
    }
    if (requestedCodes.isNotEmpty || pid != null) {
      return response(
        'The requested reference is not available in the supplied evidence. I cannot infer its meaning or whether it is active. Provide a supported reference or a current diagnostic scan.',
        'unsupported',
        focus: focus,
      );
    }
    final topics = <String>[
      if (RegExp(r'\brpm\b|engine speed|kelajuan enjin').hasMatch(query)) 'rpm',
      if (RegExp(r'\bfuel\b|bahan api').hasMatch(query)) 'fuel',
      if (RegExp(r'mileage|odometer|perbatuan').hasMatch(query)) 'mileage',
    ];
    if (topics.isEmpty &&
        {'rpm', 'fuel', 'mileage'}.contains(previousFocus) &&
        followUp) {
      topics.add(previousFocus!);
    }
    if (topics.isNotEmpty) {
      final readings = context['readings'] as Map? ?? const {};
      final parts = <String>[];
      for (final topic in topics) {
        final reading = readings[topic] as Map? ?? const {};
        final value = reading['value'];
        final state = reading['state'] ?? 'missing';
        if (value is num && value.isFinite && state == 'recorded') {
          parts.add(
            'Recorded $topic: ${number(value)} ${reading['unit'] ?? ''}. Recorded at: ${reading['recorded_at'] ?? 'timestamp unavailable'}.',
          );
        } else {
          parts.add(
            '${topic.toUpperCase()} is $state; no current measurement can be inferred.',
          );
        }
      }
      parts.add('These records cannot establish current vehicle health.');
      return response(
        parts.join(' '),
        'reading',
        focus: topics.length == 1 ? topics.single : null,
      );
    }
    if (RegExp(r'maintenance|service|oil change|penyelenggaraan|selang servis')
        .hasMatch(query)) {
      final due = context['maintenance_due'] as List? ?? const [];
      return response(
        '${due.isEmpty ? 'No due item is supplied in the available maintenance record. ' : 'Your supplied schedule lists these due items: ${due.join(', ')}. '}Confirm the recorded schedule and service history; an OEM service interval cannot be inferred.',
        'maintenance',
        focus: 'maintenance',
      );
    }
    return response(
      'I can explain supplied fault-code references, recorded readings and maintenance records. Which vehicle topic would you like to discuss?',
      'clarify',
      clarify: true,
    );
  }

  static String number(num value) => value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toString();

  static Set<String> _numbers(String text) =>
      RegExp(r'(?<!\w)-?\d+(?:\.\d+)?')
          .allMatches(text)
          .map((m) => double.parse(m[0]!).toString())
          .toSet();

  /// Reject malformed structure, invented citations/readings and changed routing.
  static String validate(
    Object? raw,
    Map<String, Object?> expected,
    Map<String, Object?> context,
  ) {
    const keys = {
      'answer',
      'intent',
      'focus',
      'evidence_ids',
      'needs_clarification',
    };
    if (raw is! Map ||
        raw.length != keys.length ||
        !keys.every(raw.containsKey)) {
      throw const FormatException('Invalid vehicle-chat fields');
    }
    final answer = raw['answer'];
    if (answer is! String ||
        answer.trim().isEmpty ||
        answer.length > 1400 ||
        answer.trim().split(RegExp(r'\s+')).length > 140 ||
        answer.contains('<|') ||
        answer.contains('|>')) {
      throw const FormatException('Invalid vehicle-chat answer');
    }
    for (final key in keys.difference({'answer'})) {
      if (jsonEncode(raw[key]) != jsonEncode(expected[key])) {
        throw FormatException('Invalid vehicle-chat $key');
      }
    }
    if (expected['intent'] == 'urgent' && answer != urgentAction) {
      throw const FormatException('Changed urgent action');
    }
    if (RegExp(
      r'\b(?:safe to drive|you can drive|definitely failed|guaranteed|always replace)\b',
      caseSensitive: false,
    ).hasMatch(answer)) {
      throw const FormatException('Unsupported diagnosis');
    }
    final refs = (context['references'] as List? ?? const [])
        .cast<Map<String, Object?>>();
    var remainder = answer;
    for (final ref in refs) {
      remainder = remainder.replaceAll(ref['title'] as String, '');
    }
    if (procedure.hasMatch(remainder) ||
        RegExp(r'[$€]|\b(?:USD|EUR)\b').hasMatch(remainder)) {
      throw const FormatException('Unsupported procedure or price');
    }
    final allowedNumbers = _numbers(jsonEncode(context));
    if (!_numbers(answer).every(allowedNumbers.contains)) {
      throw const FormatException('Invented numeric evidence');
    }
    final focus = expected['focus'] as String?;
    final selected = refs.where((r) => r['id'] == focus).firstOrNull;
    if (focus != null && focus.startsWith('dtc:')) {
      final allowedCodes = {
        focus.substring(4),
        ...codes
            .allMatches(jsonEncode(selected))
            .map((m) => m[0]!.toUpperCase()),
      };
      if (!codes
          .allMatches(answer)
          .every((m) => allowedCodes.contains(m[0]!.toUpperCase()))) {
        throw const FormatException('Substituted fault code');
      }
    }
    final lower = answer.toLowerCase();
    if (expected['intent'] == 'definition' &&
        selected != null &&
        !lower.contains((selected['title'] as String).toLowerCase())) {
      throw const FormatException('Missing reference definition');
    }
    if (expected['intent'] == 'causes' || expected['intent'] == 'symptoms') {
      final labels =
          selected?[expected['intent'] == 'causes'
                  ? 'possible_causes'
                  : 'possible_symptoms']
              as List? ??
          const [];
      if (labels.isNotEmpty &&
          !labels.any((s) => lower.contains((s as String).toLowerCase()))) {
        throw const FormatException('Missing supplied reference');
      }
      if (!RegExp(
        r'possible|possibilit|not (?:a )?confirmed|not been confirmed|does not list',
      ).hasMatch(lower)) {
        throw const FormatException('Missing uncertainty');
      }
    }
    if (expected['intent'] == 'reading') {
      if (!_numbers(expected['answer'] as String)
              .every(_numbers(answer).contains) ||
          !lower.contains('cannot establish')) {
        throw const FormatException('Missing reading or evidence limits');
      }
    }
    // This export was trained on the audited reference renderer. Unreviewed
    // paraphrases cannot introduce a diagnosis merely by preserving the IDs.
    String normalized(String value) =>
        value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
    if (normalized(answer) != normalized(expected['answer'] as String)) {
      throw const FormatException('Unreviewed vehicle-chat claim');
    }
    return answer.trim();
  }
}
