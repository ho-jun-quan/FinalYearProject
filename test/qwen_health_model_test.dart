import 'dart:async';
import 'dart:convert';

import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/health/health_model.dart';
import 'package:carcare_mobileapp/features/health/qwen_health_model.dart';
import 'package:carcare_mobileapp/features/health/qwen_runtime.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _answer =
    '{"explanation":"Engine speed: 820 rpm. Fuel tank level is unavailable. The DTC scan is incomplete or unavailable. These readings alone cannot establish vehicle health."}';
final _now = DateTime.utc(2026, 11, 7, 12);

TelemetrySample _sample(
  String metric,
  double value,
  String unit, {
  DateTime? at,
}) => TelemetrySample(
  id: metric,
  vehicleId: 'car',
  metric: metric,
  value: value,
  unit: unit,
  timestamp: at ?? _now.subtract(const Duration(days: 4)),
);

class _Runtime implements QwenRuntime {
  bool supported = true;
  int statusCalls = 0;
  int generateCalls = 0;
  int cancellations = 0;
  int unloads = 0;
  String? prompt;
  String answer = _answer;
  Completer<String>? pending;
  @override
  Future<QwenRuntimeStatus> status() async {
    statusCalls++;
    return QwenRuntimeStatus(
      supported: supported,
      loaded: supported,
      modelId: 'carcare-rpm-q4-v1',
    );
  }

  @override
  Future<QwenRuntimeStatus> load() => status();
  @override
  Future<String> generate({
    required String prompt,
    required String requestId,
    int maxTokens = 128,
  }) async {
    generateCalls++;
    this.prompt = prompt;
    return pending == null ? answer : await pending!.future;
  }

  @override
  Future<void> cancel([String? requestId]) async {
    cancellations++;
  }

  @override
  Future<void> unload() async {
    unloads++;
  }
}

QwenHealthModel _model(
  _Runtime runtime, {
  Duration timeout = const Duration(seconds: 10),
}) => QwenHealthModel(
  runtime: runtime,
  now: () => _now,
  timeout: timeout,
  readAsset: (path) async => path.endsWith('.json')
      ? jsonEncode({'model_id': 'carcare-rpm-q4-v1'})
      : 'Explain supplied evidence only.',
);

Future<void> _untilGenerated(_Runtime runtime) async {
  for (var attempt = 0; attempt < 30 && runtime.generateCalls == 0; attempt++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(runtime.generateCalls, 1);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('normal assessment preserves dated fuel history and undated mileage without inference', () async {
    final runtime = _Runtime();
    final result = await _model(runtime).assess(
      telemetry: [_sample('rpm', 820, 'rpm'), _sample('fuel', 45, '%')],
      faults: [],
      mileage: 55000,
    );
    expect(runtime.statusCalls, 0);
    expect(result.degraded, isTrue);
    expect(result.findings.join(' '), contains('45'));
    expect(result.findings.join(' '), contains('55000'));
    expect(result.findings.join(' '), contains('2026-11-03'));
    expect(result.recordedRpmAvailable, isTrue);
  });

  test('explicit historical RPM replay retains other facts and labels hypothetical time', () async {
    final runtime = _Runtime();
    final result = await _model(runtime).explainRecordedRpm(
      telemetry: [_sample('rpm', 820, 'rpm'), _sample('fuel', 45, '%')],
      faults: [],
      mileage: 55000,
    );
    expect(runtime.generateCalls, 1);
    expect(runtime.prompt, contains('2000-01-01'));
    expect(
      runtime.prompt,
      contains(
        'Explain the recorded engine speed in this hypothetical offline replay.',
      ),
    );
    expect(runtime.prompt, contains('820'));
    expect(runtime.prompt, isNot(contains('55000')));
    expect(result.isRecordedReplay, isTrue);
    expect(result.usedOfflineExplanation, isTrue);
    expect(result.recordedAt, _now.subtract(const Duration(days: 4)));
    expect(result.findings.join(' '), contains('55000'));
    expect(result.findings.join(' '), contains('45'));
  });

  test(
    'every historical fault blocks replay without inventing a current status',
    () async {
      final runtime = _Runtime();
      final result = await _model(runtime).explainRecordedRpm(
        telemetry: [_sample('rpm', 820, 'rpm')],
        faults: [
          FaultSnapshot(
            id: 'fault',
            vehicleId: 'car',
            codes: ['P0301'],
            timestamp: _now.subtract(const Duration(days: 20)),
          ),
        ],
      );
      expect(runtime.statusCalls, 0);
      expect(result.recordedRpmAvailable, isFalse);
      expect(result.message, contains('current status is unknown'));
      expect(result.findings.join(' '), contains('P0301'));
    },
  );

  test(
    'active critical warning blocks replay before assets or runtime load',
    () async {
      final runtime = _Runtime();
      final result = await _model(runtime).explainRecordedRpm(
        telemetry: [_sample('rpm', 820, 'rpm')],
        faults: [],
        urgentWarning: true,
      );
      expect(runtime.statusCalls, 0);
      expect(result.severity, 'urgent');
      expect(result.action, startsWith('Stop in a safe place'));
      expect(result.recordedRpmAvailable, isFalse);
      expect(result.message, contains('critical warning'));
    },
  );

  test(
    'unreviewed extra engine signals keep replay on fixed guidance',
    () async {
      final runtime = _Runtime();
      final result = await _model(runtime).explainRecordedRpm(
        telemetry: [
          _sample('rpm', 820, 'rpm'),
          _sample('ems700:warning', 1, ''),
        ],
        faults: [],
      );
      expect(runtime.statusCalls, 0);
      expect(result.recordedRpmAvailable, isFalse);
    },
  );

  test('unknown RPM units and future timestamps are never coerced into usable readings', () async {
    final runtime = _Runtime();
    final model = _model(runtime);
    for (final sample in [
      _sample('rpm', 820, 'unknown'),
      _sample('rpm', 820, 'rpm', at: _now.add(const Duration(days: 1))),
    ]) {
      final result = await model.explainRecordedRpm(
        telemetry: [sample],
        faults: [],
      );
      expect(result.recordedRpmAvailable, isFalse);
    }
    expect(runtime.generateCalls, 0);
  });

  test('unsupported runtime returns recorded facts and a retryable fixed explanation', () async {
    final runtime = _Runtime()..supported = false;
    final result = await _model(
      runtime,
    ).explainRecordedRpm(telemetry: [_sample('rpm', 820, 'rpm')], faults: []);
    expect(result.state, HealthState.unavailable);
    expect(result.degraded, isTrue);
    expect(result.recordedRpmAvailable, isTrue);
    expect(runtime.generateCalls, 0);
  });

  test('invented numeric output is rejected by the host guard', () async {
    final runtime = _Runtime()
      ..answer = '{"explanation":"Engine speed is 1500 rpm."}';
    final result = await _model(
      runtime,
    ).explainRecordedRpm(telemetry: [_sample('rpm', 820, 'rpm')], faults: []);
    expect(result.degraded, isTrue);
    expect(result.usedOfflineExplanation, isFalse);
    expect(result.message, isNot(contains('1500')));
  });

  test('invented nonnumeric diagnoses cannot pass an RPM explanation', () async {
    final runtime = _Runtime()
      ..answer =
          '{"explanation":"Engine speed: 820 rpm. The engine has a misfire and needs a new ignition coil. These readings alone cannot establish vehicle health."}';
    final result = await _model(
      runtime,
    ).explainRecordedRpm(telemetry: [_sample('rpm', 820, 'rpm')], faults: []);
    expect(result.usedOfflineExplanation, isFalse);
    expect(result.failureCode, 'malformed_output');
    expect(result.message, isNot(contains('ignition coil')));
  });

  test('cancellation rejects a late complete answer and unload releases the runtime', () async {
    final runtime = _Runtime()..pending = Completer<String>();
    final model = _model(runtime);
    final pending = model.explainRecordedRpm(
      telemetry: [_sample('rpm', 820, 'rpm')],
      faults: [],
    );
    final rejected = expectLater(pending, throwsA(isA<QwenCancelled>()));
    await _untilGenerated(runtime);
    await model.unload();
    runtime.pending!.complete(_answer);
    await rejected;
    expect(runtime.cancellations, greaterThan(0));
    expect(runtime.unloads, 1);
  });

  test(
    'generation timeout cancels work and keeps a deterministic response',
    () async {
      final runtime = _Runtime()..pending = Completer<String>();
      final result = await _model(
        runtime,
        timeout: const Duration(milliseconds: 5),
      ).explainRecordedRpm(telemetry: [_sample('rpm', 820, 'rpm')], faults: []);
      expect(result.state, HealthState.unavailable);
      expect(result.degraded, isTrue);
      expect(runtime.cancellations, greaterThan(0));
      runtime.pending!.complete(_answer);
    },
  );

  test('channel runtime rejects mismatched request IDs', () async {
    const channel = MethodChannel('carcare/qwen-test');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {'requestId': 'other', 'text': _answer},
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final runtime = MethodChannelQwenRuntime(channel: channel);
    await expectLater(
      runtime.generate(prompt: 'test', requestId: 'expected'),
      throwsFormatException,
    );
  });

  test(
    'queued native unload cannot hang navigation or account changes',
    () async {
      const channel = MethodChannel('carcare/qwen-cleanup-test');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final nativeCleanup = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'unload') await nativeCleanup.future;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final runtime = MethodChannelQwenRuntime(
        channel: channel,
        cleanupTimeout: const Duration(milliseconds: 5),
      );
      await runtime.load();
      await runtime.unload().timeout(const Duration(seconds: 1));
      expect(nativeCleanup.isCompleted, isFalse);
      nativeCleanup.complete();
    },
  );

  test(
    'incomplete zero-RPM model fragment uses the complete fixed explanation',
    () async {
      final runtime = _Runtime()
        ..answer =
            '{"explanation":"Engine speed in this recorded replay is 0."}';
      final result = await _model(
        runtime,
      ).explainRecordedRpm(telemetry: [_sample('rpm', 0, 'rpm')], faults: []);
      expect(result.usedOfflineExplanation, isFalse);
      expect(result.degraded, isTrue);
      expect(result.message, contains('Engine speed: 0 rpm.'));
      expect(result.message, contains('cannot establish vehicle health'));
    },
  );

  test('unused runtime cleanup never contacts the native channel', () async {
    const channel = MethodChannel('carcare/qwen-unused-test');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final runtime = MethodChannelQwenRuntime(channel: channel);
    await runtime.cancel();
    await runtime.unload();
    expect(calls, 0);
  });
}
