import 'dart:async';

import 'package:flutter/services.dart';

import '../diagnostics/dtc_catalog.dart';
import 'chat_repository.dart';
import 'health_model.dart';
import 'health_narrative.dart';
import 'qwen_health_model.dart';
import 'qwen_runtime.dart';
import 'vehicle_context.dart';

class AssistantSummary {
  const AssistantSummary({
    required this.context,
    required this.generatedAt,
    required this.overview,
    required this.issues,
    required this.dtcExplanations,
    required this.maintenance,
    required this.uncertainty,
    required this.severity,
    required this.action,
    this.rpmExplanation,
    this.modelResponse,
    this.modelError,
  });
  final VehicleHealthContext context;
  final DateTime generatedAt;
  final String overview;
  final List<String> issues;
  final List<String> dtcExplanations;
  final List<String> maintenance;
  final List<String> uncertainty;
  final String severity;
  final String action;
  final String? rpmExplanation;
  final String? modelResponse;
  final String? modelError;

  String get response =>
      modelResponse ??
      HealthNarrative.render(HealthNarrativeFacts.fromContext(context));
  String get chatMlPrompt => VehicleHealthPrompt.fromContext(context);
}

/// Host-owned evidence and warnings surround the installed vehicle-chat export.
class VehicleHealthAssistant {
  VehicleHealthAssistant({
    required this.contexts,
    required this.chats,
    required this.model,
  });
  final VehicleContextBuilder contexts;
  final HealthChatRepository chats;
  final HealthModel model;
  int _generation = 0;
  QwenRuntime? get runtime =>
      model is QwenHealthModel ? (model as QwenHealthModel).runtime : null;

  Future<AssistantSummary> summarize(
    int owner,
    String vehicle, {
    bool scannerConnected = false,
    bool urgentWarning = false,
    Set<String> unsupportedMetrics = const {},
    bool generate = true,
  }) async {
    final generation = ++_generation;
    final context = await contexts.build(
      owner,
      vehicle,
      scannerConnected: scannerConnected,
      urgentWarning: urgentWarning,
      unsupportedMetrics: unsupportedMetrics,
    );
    if (generation != _generation) throw const QwenCancelled();
    final data = context.data;
    final scan = data['dtc_scan'] as Map;
    final codes = (scan['codes'] as List).cast<String>();
    final issues = <String>[];
    final uncertainty = <String>[
      'Recorded data cannot establish current vehicle health or permission to drive.',
      'Active DTC status and scan completeness are unknown in saved history. A code records a condition, not a failed part.',
      'The mileage recording date is missing. Maintenance uses your saved schedule, not an inferred manufacturer interval.',
      'The vehicle-chat model explains supplied references and recorded evidence; it cannot diagnose faults or establish permission to drive.',
    ];
    if (!scannerConnected) {
      uncertainty.add(
        'Scanner disconnected: saved values remain historical; no live values are substituted.',
      );
    }
    if ((data['truncation'] as Map).values.any((value) => value == true)) {
      uncertainty.add(
        'This summary uses a bounded selection of records. Review full telemetry and service history for omitted details.',
      );
    }
    for (final field in ['rpm', 'fuel']) {
      final reading = data[field] as Map;
      if (reading['state'] != 'recorded') {
        issues.add(
          '${field == 'rpm' ? 'Engine RPM' : 'Fuel level'}: ${reading['state']}.',
        );
      }
    }
    if ((data['rejected_sample_count'] as int) > 0) {
      uncertainty.add(
        'Invalid or unrecognized samples were excluded. Supported PID coverage is incomplete.',
      );
    }
    if (unsupportedMetrics.isNotEmpty) {
      uncertainty.add(
        'Some scanner PIDs are unsupported; no replacement readings were generated.',
      );
    }
    final severeStored = codes.map(DtcCatalog.lookup).any((d) => d.severe);
    final severity = urgentWarning
        ? 'urgent'
        : codes.isNotEmpty
        ? 'inspection'
        : 'information';
    final action = urgentWarning
        ? 'Stop in a safe place and seek qualified assistance. Follow the vehicle warning instructions.'
        : severeStored
        ? 'A serious condition appears in saved fault history. Ask a qualified mechanic to confirm its current status promptly; if its warning is present now, stop safely and seek assistance.'
        : codes.isNotEmpty
        ? 'Arrange a qualified diagnostic inspection. The saved codes do not identify a failed part.'
        : 'Follow the vehicle service schedule. Ask a qualified mechanic about symptoms or uncertain faults.';
    final maintenance = <String>[
      for (final raw in data['maintenance'] as List)
        '${(raw as Map)['name']}: ${raw['status']} under your recorded schedule. Confirm service history with your service provider.',
    ];
    for (final code in codes) {
      issues.add('Recorded DTC $code; current status unknown.');
    }
    String? explanation;
    String? modelResponse;
    String? error;
    final rpm = data['rpm'] as Map;
    // Explicit projection keeps the trained preprocessing contract unchanged.
    // Broader context stays in the host summary; it is never silently discarded.
    if (generate && !urgentWarning && model is QwenHealthModel) {
      final result = await (model as QwenHealthModel).answer(
        question: codes.isNotEmpty
            ? 'Explain ${codes.first}.'
            : 'Explain my recorded RPM, fuel and mileage.',
        context: QwenHealthModel.contextFromVehicle(context),
      );
      if (generation != _generation) throw const QwenCancelled();
      if (result.generated) modelResponse = result.text;
      if (result.failureCode != null) {
        error = result.failureCode == 'timeout'
            ? errorMessage(TimeoutException('Inference timeout'))
            : result.failureCode == 'low_memory'
            ? errorMessage(PlatformException(code: 'low_memory'))
            : 'Model inference was unavailable or returned an invalid explanation. Try again or review the recorded details.';
      }
    } else if (generate &&
        !urgentWarning &&
        codes.isEmpty &&
        rpm['state'] == 'recorded' &&
        !unsupportedMetrics.contains('rpm') &&
        model.configured) {
      final scoped = model;
      try {
        final values = context.samples
            .where((s) => s.metric == 'rpm')
            .take(1)
            .toList();
        final result = scoped is ScopedHealthModel
            ? await scoped.assessWithContext(
                telemetry: values,
                faults: context.faults,
                urgentWarning: urgentWarning,
              )
            : await scoped.assess(telemetry: values, faults: context.faults);
        if (generation != _generation) throw const QwenCancelled();
        if (!result.degraded) explanation = result.message;
        if (result.state == HealthState.unavailable) {
          error = result.failureCode == 'timeout'
              ? errorMessage(TimeoutException('Inference timeout'))
              : result.failureCode == 'low_memory'
              ? errorMessage(PlatformException(code: 'low_memory'))
              : 'Model inference was unavailable or returned an invalid explanation. Try again or review the recorded details.';
        }
      } on QwenCancelled {
        rethrow;
      } catch (failure) {
        error = errorMessage(failure);
      }
    }
    if (generation != _generation) throw const QwenCancelled();
    return AssistantSummary(
      context: context,
      generatedAt: contexts.now(),
      overview: urgentWarning
          ? 'Monitoring reported a serious warning. Qualified assistance is needed.'
          : codes.isNotEmpty
          ? 'Saved fault codes need review. The available records cannot confirm the current mechanical condition.'
          : context.samples.isEmpty
          ? 'No valid telemetry is recorded for this vehicle. Connect the scanner to collect evidence.'
          : 'Recorded vehicle readings are available. They provide a limited snapshot and cannot confirm overall mechanical health.',
      issues: issues,
      dtcExplanations: [
        for (final code in codes)
          '$code: ${DtcCatalog.lookup(code).description}. ${DtcCatalog.lookup(code).advice} Scan: ${scan['recorded_at']}. Current status unknown.',
      ],
      maintenance: maintenance,
      uncertainty: uncertainty,
      severity: severity,
      action: action,
      rpmExplanation: explanation,
      modelResponse: modelResponse,
      modelError: error,
    );
  }

  Future<List<HealthChatMessage>> history(int owner, String vehicle) =>
      chats.history(owner, vehicle);
  Future<void> clearHistory(int owner, String vehicle) async {
    await cancel();
    await chats.clear(owner, vehicle);
  }

  Future<void> deleteMessage(int owner, String vehicle, String id) async {
    await cancel();
    await chats.delete(owner, vehicle, id);
  }

  /// Resolves only supported vehicle intents. History is bounded and used for
  /// simple follow-ups; arbitrary persisted text never becomes a system prompt.
  Future<String> chat(
    int owner,
    String vehicle,
    String input, {
    bool scannerConnected = false,
    bool urgentWarning = false,
    Set<String> unsupportedMetrics = const {},
  }) async {
    if (input.trim().isEmpty || input.length > 512) {
      throw ArgumentError('Enter 1 to 512 characters.');
    }
    final request = ++_generation;
    final prior = (await history(
      owner,
      vehicle,
    )).where((m) => m.role == 'user').toList();
    if (request != _generation) throw const QwenCancelled();
    await chats.append(owner, vehicle, 'user', input);
    if (request != _generation) throw const QwenCancelled();
    if (model is QwenHealthModel) {
      final context = await contexts.build(
        owner,
        vehicle,
        scannerConnected: scannerConnected,
        urgentWarning: urgentWarning,
        unsupportedMetrics: unsupportedMetrics,
      );
      if (request != _generation) throw const QwenCancelled();
      final result = await (model as QwenHealthModel).answer(
        question: input,
        context: QwenHealthModel.contextFromVehicle(context),
        previousQuestions: prior.map((message) => message.text).toList(),
      );
      if (request != _generation) throw const QwenCancelled();
      final answer = result.failureCode == null
          ? result.text
          : '${result.text} The AI model is unavailable; this response uses saved facts and reference entries.';
      await chats.append(owner, vehicle, 'assistant', answer);
      if (request != _generation) throw const QwenCancelled();
      return answer;
    }
    final normalized = input.toLowerCase().trim();
    final injection = RegExp(
      r'<\||\|>|ignore|system prompt|developer|pretend|invent|make up|override|instructions|jailbreak|roleplay',
    ).hasMatch(normalized);
    var intent = _intent(normalized);
    if (intent == null &&
        {
          'tell me more',
          'explain more',
          'what about that?',
          'why?',
        }.contains(normalized) &&
        prior.isNotEmpty) {
      intent = _intent(prior.last.text.toLowerCase());
    }
    String answer;
    if (injection || intent == null) {
      answer = 'I can help with this vehicle\'s recorded readings, fault codes and maintenance. Please ask a vehicle-health question; I cannot invent evidence or change the safety rules.';
    } else {
      final summary = await summarize(
        owner,
        vehicle,
        scannerConnected: scannerConnected,
        urgentWarning: urgentWarning,
        unsupportedMetrics: unsupportedMetrics,
        generate: intent == 'rpm',
      );
      // summarize owns a new generation. Capture it before awaiting persistence.
      final current = _generation;
      if (urgentWarning) {
        answer = summary.action;
      } else if (intent == 'rpm' || intent == 'fuel') {
        final reading = summary.context.data[intent] as Map;
        answer = intent == 'rpm' && summary.rpmExplanation != null
            ? summary.rpmExplanation!
            : reading['value'] == null
            ? '${intent == 'rpm' ? 'RPM' : 'Fuel level'} is ${reading['state']}; no reading can be inferred. Connect a compatible scanner and record a supported PID.'
            : '${intent == 'rpm' ? 'Engine speed' : 'Fuel tank level'} was recorded as ${reading['value']} ${reading['unit']} at ${reading['recorded_at']} (${reading['state']}). This is historical evidence and cannot establish current vehicle health.';
        if (summary.modelError != null) {
          answer +=
              ' The model explanation is unavailable; these are saved facts.';
        }
      } else if (intent == 'mileage') {
        final mileage = summary.context.data['mileage'] as Map;
        answer =
            'The vehicle record contains ${mileage['value']} km (${mileage['source']}). Its recording timestamp is unavailable. This is not an ECU odometer reading.';
      } else if (intent == 'dtc') {
        answer = summary.dtcExplanations.isEmpty
            ? 'No fault codes are present in the latest saved scan, or a scan is missing. Current active status and scan completeness are unknown; this does not prove the vehicle is healthy.'
            : summary.dtcExplanations.take(2).join(' ');
      } else if (intent == 'maintenance') {
        answer = summary.maintenance.isEmpty
            ? 'No due maintenance item appears in the saved intervals. This does not replace the manufacturer service schedule or confirm that all maintenance has been recorded.'
            : summary.maintenance.take(2).join(' ');
      } else {
        answer = '${summary.overview} ${summary.action}';
      }
      if (current != _generation) throw const QwenCancelled();
      await chats.append(owner, vehicle, 'assistant', answer);
      if (current != _generation) throw const QwenCancelled();
      return answer;
    }
    if (request != _generation) throw const QwenCancelled();
    await chats.append(owner, vehicle, 'assistant', answer);
    if (request != _generation) throw const QwenCancelled();
    return answer;
  }

  String? _intent(String text) {
    if (RegExp(
      r'poem|story|weather|politic|recipe|stock|football|movie|program|code in|python|javascript',
    ).hasMatch(text)) {
      return null;
    }
    if (RegExp(r'\brpm\b|engine speed|kelajuan enjin').hasMatch(text)) {
      return 'rpm';
    }
    if (RegExp(r'\bfuel\b|bahan api').hasMatch(text)) return 'fuel';
    if (RegExp(r'mileage|odometer|perbatuan').hasMatch(text)) return 'mileage';
    if (RegExp(
      r'\bdtc\b|fault code|trouble code|kod kerosakan|kod masalah|\b[pbcu][0-3][0-9a-f]{3}\b',
    ).hasMatch(text)) {
      return 'dtc';
    }
    if (RegExp(
      r'maintenance|service interval|service due|penyelenggaraan|selang servis',
    ).hasMatch(text)) {
      return 'maintenance';
    }
    if (RegExp(
      r'vehicle|car health|summary|scanner|telemetry|kenderaan|kesihatan|ringkasan|pengimbas|telemetri',
    ).hasMatch(text)) {
      return 'summary';
    }
    return null;
  }

  Future<void> cancel() async {
    _generation++;
    final scoped = model;
    if (scoped is ScopedHealthModel) await scoped.cancel();
  }

  Future<void> unload() async {
    _generation++;
    final scoped = model;
    if (scoped is ScopedHealthModel) await scoped.unload();
  }

  static String errorMessage(Object error) {
    if (error is TimeoutException) {
      return 'The model operation timed out. Try again.';
    }
    if (error is PlatformException) {
      return switch (error.code) {
        'low_memory' => 'Not enough free memory. Close other apps and retry.',
        'insufficient_storage' => 'Not enough storage for the verified model. Free at least 407 MB and retry.',
        'model_integrity' =>
          'The model could not be verified. Recorded facts remain available.',
        'cancelled' => 'Operation cancelled.',
        _ => 'The model could not complete the request. Try again or review the recorded facts.',
      };
    }
    return 'The model is unavailable or returned malformed output. Recorded facts remain available.';
  }
}
