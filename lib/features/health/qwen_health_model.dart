import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../diagnostics/telemetry_repository.dart';
import 'ai_contract.dart';
import 'health_model.dart';
import 'qwen_runtime.dart';

typedef HealthAssetReader = Future<String> Function(String path);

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
  Future<(String, String)>? _assets;
  int _generation = 0;
  String? _activeRequest;

  @override
  String get id => 'carcare-rpm-q4-v1';
  @override
  bool get configured => true;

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
  }) => _assess(
    telemetry: telemetry,
    faults: faults,
    mileage: mileage,
    urgentWarning: urgentWarning,
    replay: false,
  );

  @override
  Future<HealthAssessment> explainRecordedRpm({
    required List<TelemetrySample> telemetry,
    required List<FaultSnapshot> faults,
    int? mileage,
    bool urgentWarning = false,
  }) => _assess(
    telemetry: telemetry,
    faults: faults,
    mileage: mileage,
    urgentWarning: urgentWarning,
    replay: true,
  );

  TelemetrySample? _latest(List<TelemetrySample> values, String metric) {
    final matches = values.where((sample) => sample.metric == metric).toList()
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return matches.firstOrNull;
  }

  bool _valid(TelemetrySample? sample, String unit, double maximum) =>
      sample != null &&
      sample.unit.toLowerCase() == unit &&
      sample.value.isFinite &&
      sample.value >= 0 &&
      sample.value <= maximum &&
      !sample.timestamp.isAfter(now());

  Map<String, dynamic> _measurement(
    TelemetrySample? sample,
    String unit,
    double maximum, {
    bool replay = false,
  }) {
    if (sample == null) {
      return {'value': null, 'state': 'unavailable', 'age_s': null};
    }
    if (!_valid(sample, unit, maximum)) {
      return {'value': null, 'state': 'invalid', 'age_s': null};
    }
    final age = replay
        ? 0
        : now().difference(sample.timestamp).inMilliseconds / 1000;
    return {
      'value': age <= 30 ? sample.value : null,
      'state': age <= 30 ? 'valid' : 'stale',
      'age_s': age,
    };
  }

  String _stamp(DateTime date) =>
      '${date.toLocal().toIso8601String()} (local time)';

  List<String> _facts(
    List<TelemetrySample> telemetry,
    List<FaultSnapshot> faults,
    int? mileage,
  ) {
    final facts = <String>[];
    for (final entry in {
      'rpm': 'Engine speed',
      'fuel': 'Fuel tank level',
      'speed': 'Vehicle speed',
    }.entries) {
      final sample = _latest(telemetry, entry.key);
      if (sample != null) {
        facts.add(
          '${entry.value} recorded: ${sample.value} ${sample.unit} at ${_stamp(sample.timestamp)}. This is stored history.',
        );
      }
    }
    if (mileage != null) {
      facts.add(
        'Vehicle odometer shown in your record: $mileage km. A dated odometer source is not available to this explanation.',
      );
    }
    final codeTimes = <String, DateTime>{};
    for (final snapshot in faults) {
      for (final code in snapshot.codes) {
        if (codeTimes[code] == null ||
            snapshot.timestamp.isAfter(codeTimes[code]!)) {
          codeTimes[code] = snapshot.timestamp;
        }
      }
    }
    for (final code in codeTimes.keys.toList()..sort()) {
      facts.add(
        'Stored fault code $code recorded at ${_stamp(codeTimes[code]!)}. Its current status and scan completeness are unknown; arrange a diagnostic inspection.',
      );
    }
    if (faults.isNotEmpty && codeTimes.isEmpty) {
      final latest = faults.reduce(
        (a, b) => a.timestamp.isAfter(b.timestamp) ? a : b,
      );
      facts.add(
        'No codes were saved in the scan at ${_stamp(latest.timestamp)}. This does not establish a complete or current clear scan.',
      );
    }
    if (telemetry.any(
      (item) => !{'rpm', 'fuel', 'speed'}.contains(item.metric),
    )) {
      facts.add(
        'Additional stored engine readings are available in Live Vehicle Telemetry; their warning context is not established here.',
      );
    }
    return facts;
  }

  Future<(String, String)> _loadAssets() => _assets ??= (() async {
    final manifest = jsonDecode(
      await readAsset('assets/ai/model_manifest.json'),
    ) as Map<String, dynamic>;
    final modelId = manifest['model_id'];
    final system = await readAsset('assets/ai/system_prompt.txt');
    if (modelId != id || system.trim().isEmpty) {
      throw const FormatException('Offline explanation assets differ');
    }
    return (modelId as String, system.trim());
  })();

  Future<HealthAssessment> _assess({
    required List<TelemetrySample> telemetry,
    required List<FaultSnapshot> faults,
    int? mileage,
    required bool urgentWarning,
    required bool replay,
  }) async {
    final generation = ++_generation;
    final previous = _activeRequest;
    _activeRequest = null;
    if (previous != null) await runtime.cancel();
    if (generation != _generation) throw const QwenCancelled();
    final rpm = _latest(telemetry, 'rpm');
    final fuel = _latest(telemetry, 'fuel');
    final historyCodes = faults.any((snapshot) => snapshot.codes.isNotEmpty);
    final unknownSignals = telemetry.any(
      (item) => !{'rpm', 'fuel', 'speed'}.contains(item.metric),
    );
    final safeReplay =
        _valid(rpm, 'rpm', 16383.75) &&
        !urgentWarning &&
        !historyCodes &&
        !unknownSignals;
    final requestId = 'rpm-${now().microsecondsSinceEpoch}-$generation';
    final date = now().toUtc().toIso8601String().substring(0, 10);
    final request = <String, dynamic>{
      'schema_version': '1.0',
      'request_id': requestId,
      'question': replay
          ? 'Explain the recorded engine speed in this hypothetical offline replay. '
                'The replay clock starts at the sample, so age zero and the reference '
                'date are hypothetical assumptions. This is not current vehicle data.'
          : 'Summarize the recorded engine RPM and explain the limits of this evidence.',
      'as_of': replay ? '2000-01-01' : date,
      'vehicle': {'make': null, 'model': null, 'year': null, 'fuel_type': null},
      'rpm': _measurement(rpm, 'rpm', 16383.75, replay: replay),
      'fuel_pct': replay
          ? {'value': null, 'state': 'unavailable', 'age_s': null}
          : _measurement(fuel, '%', 100),
      'mileage': {'km': null, 'source': 'unknown', 'recorded_at': null},
      'dtc_scan': 'unavailable',
      'dtcs': <Map<String, dynamic>>[],
      'indicators': {
        'mil': 'unknown',
        'oil_pressure_warning': null,
        'overheat_warning': null,
        'brake_warning': null,
      },
      'maintenance': <Map<String, dynamic>>[],
    };
    final evidence = AiContract.prepare(request);
    var answer = AiContract.fallback(evidence);
    var degraded = true;
    var usedModel = 'deterministic-fallback';
    var unavailable = false;
    String? failureCode;
    final findings = _facts(telemetry, faults, mileage);
    // The app does not store DTC status/completeness or a dated odometer.
    // Retain those historical facts above and block broad inference rather
    // than fabricating contract fields to make the request eligible.
    final eligible = replay
        ? safeReplay
        : AiContract.rpmScopeEligible(evidence) &&
              mileage == null &&
              !historyCodes &&
              !urgentWarning &&
              !unknownSignals &&
              telemetry.every((sample) => sample.metric == 'rpm');
    if (urgentWarning) {
      answer = 'A critical warning was reported by monitoring. Follow the vehicle warning instructions and seek qualified assistance. The recorded RPM explanation is paused.';
    } else if (historyCodes) {
      answer = 'Fault codes appear in stored history. Their current status is unknown. Arrange a diagnostic inspection; a recorded RPM explanation cannot assess these faults.';
    } else if (replay && !safeReplay) {
      answer = 'A usable recorded engine-speed reading and clear warning context are needed for this limited explanation. Review the stored readings and fault history.';
    } else if (eligible) {
      _activeRequest = requestId;
      try {
        final (modelId, system) = await _loadAssets();
        if (generation != _generation) throw const QwenCancelled();
        var status = await runtime.status();
        if (!status.supported) {
          throw StateError('Offline explanation unavailable');
        }
        if (!status.loaded) {
          status = await runtime.load().timeout(
            timeout,
            onTimeout: () {
              unawaited(runtime.cancel());
              throw TimeoutException('Explanation preparation timeout');
            },
          );
        }
        if (generation != _generation) throw const QwenCancelled();
        if (!status.loaded || status.modelId != modelId) {
          throw StateError('Offline explanation unavailable');
        }
        final text = await runtime
            .generate(
              prompt: AiContract.renderPrompt(evidence, system),
              requestId: requestId,
            )
            .timeout(
              timeout,
              onTimeout: () {
                unawaited(runtime.cancel(requestId));
                throw TimeoutException('Explanation timeout');
              },
            );
        if (generation != _generation || _activeRequest != requestId) {
          throw const QwenCancelled();
        }
        final decoded = jsonDecode(text);
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('Expected an explanation object');
        }
        final candidate = AiContract.checkModelOutput(decoded, evidence);
        // A syntactically valid fragment can still omit the evidence limits.
        // Prefer the complete fixed explanation over a truncated model answer.
        if (candidate.split(RegExp(r'\s+')).length < 20) {
          throw const FormatException('Incomplete recorded RPM explanation');
        }
        if (!_groundedRpmText(candidate)) {
          throw const FormatException('Unsupported RPM explanation claim');
        }
        answer = candidate;
        usedModel = modelId;
        degraded = false;
      } on QwenCancelled {
        rethrow;
      } catch (failure) {
        unavailable = true;
        failureCode = failure is TimeoutException
            ? 'timeout'
            : failure is FormatException
            ? 'malformed_output'
            : failure is PlatformException
            ? failure.code
            : 'unavailable';
        _assets = null;
        findings.add(
          'The offline explanation is unavailable right now. The recorded facts remain available; you can retry.',
        );
      } finally {
        if (_activeRequest == requestId) _activeRequest = null;
      }
    }
    if (generation != _generation) throw const QwenCancelled();
    final response = AiContract.envelope(evidence, answer, usedModel, degraded);
    return HealthAssessment(
      state: unavailable ? HealthState.unavailable : HealthState.ready,
      message: response['answer'] as String,
      sampleCount: telemetry.length,
      mileage: mileage,
      findings: findings,
      modelId: usedModel,
      generatedAt: now(),
      recordedAt: rpm?.timestamp,
      recordedRpmAvailable: safeReplay,
      isRecordedReplay: replay && safeReplay,
      usedOfflineExplanation: !degraded,
      degraded: degraded,
      failureCode: failureCode,
      action: urgentWarning
          ? "Stop in a safe place and seek qualified assistance. Follow the vehicle owner's manual; do not attempt repairs here."
          : response['action'] as String?,
      severity: urgentWarning ? 'urgent' : response['severity'] as String?,
    );
  }

  // Numeric validation alone cannot detect an invented diagnosis. This export
  // may only express reviewed RPM evidence and limitation sentences. Unreviewed
  // paraphrases use the deterministic fallback, even when they seem plausible.
  static bool _groundedRpmText(String text) {
    final sentences = text.split(RegExp(r'(?<=[.!?])\s+'));
    final reading = RegExp(
      r'^(?:Engine speed: |Engine speed in this recorded replay is |Recorded engine speed is )[0-9]+(?:\.[0-9]+)? rpm\.$',
    );
    const allowed = {
      'RPM measures how fast the engine turns.',
      'Fuel tank level is unavailable.',
      'Fuel level and the DTC scan are unavailable.',
      'The DTC scan is incomplete or unavailable.',
      'These readings alone cannot establish vehicle health.',
      'This recorded sample cannot establish current vehicle health.',
    };
    return sentences.every((s) => allowed.contains(s) || reading.hasMatch(s)) &&
        sentences.any(reading.hasMatch) &&
        sentences.any((s) => s.contains('cannot establish'));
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
