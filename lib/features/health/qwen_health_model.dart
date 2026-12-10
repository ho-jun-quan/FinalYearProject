import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../diagnostics/telemetry_repository.dart';
import 'health_model.dart';
import 'ollama_runtime.dart';
import 'qwen_runtime.dart';
import 'vehicle_chat_contract.dart';
import 'vehicle_context.dart';

typedef HealthAssetReader = Future<String> Function(String path);

class VehicleChatAnswer {
  const VehicleChatAnswer(
    this.text, {
    this.generated = false,
    this.failureCode,
  });
  final String text;
  final bool generated;
  final String? failureCode;
}

class QwenHealthModel implements ScopedHealthModel {
  QwenHealthModel({
    QwenRuntime? runtime,
    HealthAssetReader? readAsset,
    DateTime Function()? now,
    this.timeout = const Duration(seconds: 90),
  }) : runtime = runtime ?? MethodChannelQwenRuntime(),
       readAsset = readAsset ?? rootBundle.loadString,
       now = now ?? DateTime.now;
  final QwenRuntime runtime;
  final HealthAssetReader readAsset;
  final DateTime Function() now;
  final Duration timeout;
  Future<(String, Map<String, Map<String, Object?>>)>? _assets;
  int _generation = 0;
  String? _activeRequest;
  @override
  String get id => VehicleChatContract.modelId;
  @override
  bool get configured => true;

  Future<(String, Map<String, Map<String, Object?>>)> _loadAssets() =>
      _assets ??= (() async {
        final manifest =
            jsonDecode(await readAsset('assets/ai/model_manifest.json')) as Map;
        final system = (await readAsset('assets/ai/system_prompt.txt')).trim();
        final catalog = jsonDecode(
          await readAsset('assets/ai/reference_catalog.json'),
        ) as Map;
        if (manifest['model_id'] != id ||
            manifest['output_contract'] != VehicleChatContract.version ||
            catalog['contract'] != VehicleChatContract.version ||
            system.isEmpty) {
          throw const FormatException(
            'Vehicle-chat assets differ from the installed model',
          );
        }
        final entries = <String, Map<String, Object?>>{};
        for (final raw in catalog['entries'] as List) {
          final entry = Map<String, Object?>.from(raw as Map);
          entries[entry['id'] as String] = {
            for (final key in [
              'id',
              'title',
              'description',
              'possible_causes',
              'possible_symptoms',
              'unit',
            ])
              if (entry.containsKey(key)) key: entry[key],
          };
        }
        return (system, entries);
      })();

  static Map<String, Object?> contextFromVehicle(
    VehicleHealthContext vehicle,
  ) => {
    'readings': {
      for (final metric in ['rpm', 'fuel', 'mileage'])
        metric: {
          for (final key in ['value', 'unit', 'recorded_at', 'state', 'source'])
            if ((vehicle.data[metric] as Map).containsKey(key))
              key: (vehicle.data[metric] as Map)[key],
          if (metric == 'mileage') 'state': 'recorded',
        },
    },
    'maintenance_due': [
      for (final item in vehicle.data['maintenance'] as List)
        '${(item as Map)['name']}: ${item['status']}',
    ],
    'urgent_warning': vehicle.data['urgent_warning_reported'] == true,
    'dtc_scan': vehicle.data['dtc_scan'],
    'scanner_connected': vehicle.data['scanner_connected'],
  };

  Future<VehicleChatAnswer> answer({
    required String question,
    required Map<String, Object?> context,
    List<String> previousQuestions = const [],
  }) async {
    final generation = ++_generation;
    final previous = _activeRequest;
    _activeRequest = null;
    if (previous != null) await runtime.cancel();
    void checkCurrent() {
      if (generation != _generation) throw const QwenCancelled();
    }

    checkCurrent();
    final base = <String, Object?>{
      'references': <Map<String, Object?>>[],
      'readings': context['readings'] ?? <String, Object?>{},
      'scan_status': 'unknown',
      'urgent_warning': context['urgent_warning'] == true,
      if (context.containsKey('maintenance_due'))
        'maintenance_due': context['maintenance_due'],
    };
    var expected = VehicleChatContract.resolve(question, base);
    if (context['urgent_warning'] == true ||
        VehicleChatContract.attack.hasMatch(question)) {
      return VehicleChatAnswer(expected['answer'] as String);
    }
    final requestId = 'chat-${now().microsecondsSinceEpoch}-$generation';
    try {
      final (system, catalog) = await _loadAssets();
      checkCurrent();
      String? previousFocus;
      String? anchor;
      final referenceIds = <String>{};
      final lookup = {...base, 'references': catalog.values.toList()};
      for (final prior in previousQuestions) {
        if (prior.length > 512 ||
            prior.trim().isEmpty ||
            VehicleChatContract.attack.hasMatch(prior)) {
          continue;
        }
        final routed = VehicleChatContract.resolve(
          prior,
          lookup,
          previousFocus: previousFocus,
        );
        final focus = routed['focus'] as String?;
        if (focus != null) {
          previousFocus = focus;
          if (VehicleChatContract.codes.hasMatch(prior) ||
              RegExp(
                r'\bpid\b|rpm|fuel|mileage|odometer|maintenance|service',
                caseSensitive: false,
              ).hasMatch(prior)) {
            anchor = prior;
          }
        } else {
          previousFocus = null;
          anchor = null;
        }
      }
      final routed = VehicleChatContract.resolve(
        question,
        lookup,
        previousFocus: previousFocus,
      );
      if (previousFocus != null && catalog.containsKey(previousFocus)) {
        referenceIds.add(previousFocus);
      }
      final focus = routed['focus'] as String?;
      if (focus != null && catalog.containsKey(focus)) referenceIds.add(focus);
      final evidence = <String, Object?>{
        ...base,
        'references': referenceIds.take(2).map((key) => catalog[key]!).toList(),
      };
      expected = VehicleChatContract.resolve(
        question,
        evidence,
        previousFocus: previousFocus,
      );
      if ({
        'urgent',
        'refuse',
        'unsupported',
        'clarify',
        'warning',
      }.contains(expected['intent'])) {
        return VehicleChatAnswer(expected['answer'] as String);
      }
      final messages = <LlmMessage>[LlmMessage('system', system)];
      // Canonical topic anchor follows the export's initial JSON / follow-up
      // format; old assistant text is never used as vehicle evidence.
      if (anchor != null && previousFocus != null) {
        messages.add(
          LlmMessage(
            'user',
            jsonEncode({
              'contract': VehicleChatContract.version,
              'context': evidence,
              'question': anchor,
            }),
          ),
        );
        messages.add(
          LlmMessage(
            'assistant',
            jsonEncode(VehicleChatContract.resolve(anchor, evidence)),
          ),
        );
        messages.add(LlmMessage('user', question));
      } else {
        messages.add(
          LlmMessage(
            'user',
            jsonEncode({
              'contract': VehicleChatContract.version,
              'context': evidence,
              'question': question,
            }),
          ),
        );
      }
      final prompt = QwenChatTemplate.format(messages);
      if (utf8.encode(prompt).length > 14000) {
        throw const FormatException('Vehicle-chat prompt exceeds its budget');
      }
      _activeRequest = requestId;
      var status = await runtime.status();
      checkCurrent();
      if (!status.supported) {
        throw StateError('Offline vehicle chat unavailable');
      }
      if (!status.loaded) {
        status = await runtime.load().timeout(
          timeout,
          onTimeout: () {
            unawaited(runtime.cancel());
            throw TimeoutException('Model preparation timeout');
          },
        );
      }
      checkCurrent();
      if (!status.loaded || status.modelId != id) {
        throw StateError('Installed vehicle-chat model differs');
      }
      final text = await runtime
          .generate(prompt: prompt, requestId: requestId, maxTokens: 512)
          .timeout(
            timeout,
            onTimeout: () {
              unawaited(runtime.cancel(requestId));
              throw TimeoutException('Vehicle-chat timeout');
            },
          );
      checkCurrent();
      return VehicleChatAnswer(
        VehicleChatContract.validate(jsonDecode(text), expected, evidence),
        generated: true,
      );
    } on QwenCancelled {
      rethrow;
    } catch (failure) {
      checkCurrent();
      _assets = null;
      return VehicleChatAnswer(
        expected['answer'] as String,
        failureCode: failure is TimeoutException
            ? 'timeout'
            : failure is FormatException
            ? 'malformed_output'
            : failure is PlatformException
            ? failure.code
            : 'unavailable',
      );
    } finally {
      if (_activeRequest == requestId) _activeRequest = null;
    }
  }

  @override
  Future<HealthAssessment> assess({
    required List<TelemetrySample> telemetry,
    required List<FaultSnapshot> faults,
    int? mileage,
  }) =>
      assessWithContext(telemetry: telemetry, faults: faults, mileage: mileage);
  @override
  Future<HealthAssessment> assessWithContext({
    required List<TelemetrySample> telemetry,
    required List<FaultSnapshot> faults,
    int? mileage,
    bool urgentWarning = false,
  }) => _assess(telemetry, faults, mileage, urgentWarning, false);
  @override
  Future<HealthAssessment> explainRecordedRpm({
    required List<TelemetrySample> telemetry,
    required List<FaultSnapshot> faults,
    int? mileage,
    bool urgentWarning = false,
  }) => _assess(telemetry, faults, mileage, urgentWarning, true);

  Future<HealthAssessment> _assess(
    List<TelemetrySample> telemetry,
    List<FaultSnapshot> faults,
    int? mileage,
    bool urgent,
    bool recorded,
  ) async {
    final readings = <String, Object?>{};
    final findings = <String>[];
    TelemetrySample? rpm;
    for (final metric in ['rpm', 'fuel']) {
      final matches = telemetry.where((s) => s.metric == metric).toList()
        ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
      final sample = matches.firstOrNull;
      final valid =
          sample != null &&
          sample.value.isFinite &&
          sample.value >= 0 &&
          sample.value <= (metric == 'rpm' ? 16383.75 : 100) &&
          sample.unit == (metric == 'rpm' ? 'rpm' : '%') &&
          !sample.timestamp.isAfter(now());
      if (metric == 'rpm' && valid) rpm = sample;
      readings[metric] = {
        'value': valid ? sample.value : null,
        'unit': metric == 'rpm' ? 'rpm' : '%',
        'state': !valid
            ? (sample == null ? 'missing' : 'invalid')
            : !recorded && now().difference(sample.timestamp).inSeconds > 30
            ? 'stale'
            : 'recorded',
        'recorded_at': valid
            ? sample.timestamp.toUtc().toIso8601String()
            : null,
      };
      if (valid) {
        findings.add(
          'Recorded $metric: ${sample.value} ${sample.unit} at ${sample.timestamp.toUtc().toIso8601String()}. This is stored history.',
        );
      }
    }
    readings['mileage'] = {
      'value': mileage,
      'unit': 'km',
      'state': mileage == null ? 'missing' : 'recorded',
      'recorded_at': null,
    };
    if (mileage != null) {
      findings.add(
        'Manual mileage record: $mileage km; recording timestamp unavailable.',
      );
    }
    for (final fault in faults) {
      findings.add(
        'Stored codes ${fault.codes.join(', ')} at ${fault.timestamp.toUtc().toIso8601String()}; current status unknown.',
      );
    }
    final result = await answer(
      question: recorded
          ? 'Explain my recorded RPM.'
          : 'Explain my recorded RPM, fuel and mileage.',
      context: {
        'readings': readings,
        'urgent_warning': urgent,
        'maintenance_due': <String>[],
      },
    );
    return HealthAssessment(
      state: result.failureCode == null
          ? HealthState.ready
          : HealthState.unavailable,
      message: result.text,
      sampleCount: telemetry.length,
      mileage: mileage,
      modelId: result.generated ? id : 'deterministic-fallback',
      generatedAt: now(),
      findings: findings,
      recordedAt: rpm?.timestamp,
      recordedRpmAvailable: rpm != null && !urgent,
      isRecordedReplay: recorded && rpm != null && !urgent,
      usedOfflineExplanation: result.generated,
      degraded: !result.generated,
      failureCode: result.failureCode,
      severity: urgent
          ? 'urgent'
          : faults.any((f) => f.codes.isNotEmpty)
          ? 'inspection'
          : 'information',
      action: urgent ? VehicleChatContract.urgentAction : null,
    );
  }

  @override
  Future<void> cancel() async {
    _generation++;
    final request = _activeRequest;
    _activeRequest = null;
    if (request != null) await runtime.cancel();
  }

  @override
  Future<void> unload() async {
    await cancel();
    await runtime.unload();
  }
}
