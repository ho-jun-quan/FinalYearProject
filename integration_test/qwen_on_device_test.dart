import 'dart:convert';

import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/health/ai_contract.dart';
import 'package:carcare_mobileapp/features/health/qwen_health_model.dart';
import 'package:carcare_mobileapp/features/health/qwen_runtime.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

// Uses the real Android channel/assets without opening the application database,
// logging in, changing Bluetooth settings or modifying customer records.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('verified offline model, replay, cancellation and reload', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Text('CarCare offline model validation')),
      ),
    );
    final runtime = MethodChannelQwenRuntime(
      timeout: const Duration(minutes: 3),
    );
    final results = <Map<String, Object?>>[];
    final loadWatch = Stopwatch()..start();
    final status = await runtime.status();
    expect(status.supported, isTrue, reason: status.reason);
    expect((await runtime.load()).loaded, isTrue);
    loadWatch.stop();
    final now = DateTime.now();
    final model = QwenHealthModel(runtime: runtime, now: () => now);
    try {
      for (final rpm in <double>[917, 0, 2114.75]) {
        final watch = Stopwatch()..start();
        final answer = await model.explainRecordedRpm(
          telemetry: [
            TelemetrySample(
              id: 'device-test',
              vehicleId: 'synthetic-test',
              metric: 'rpm',
              value: rpm,
              unit: 'rpm',
              timestamp: now.subtract(const Duration(days: 1)),
            ),
          ],
          faults: [],
        );
        watch.stop();
        if (rpm != 0) {
          expect(answer.usedOfflineExplanation, isTrue, reason: answer.message);
        }
        expect(answer.message, contains('health'));
        expect(answer.isRecordedReplay, isTrue);
        expect(
          answer.modelId,
          answer.usedOfflineExplanation
              ? 'carcare-rpm-q4-v1'
              : 'deterministic-fallback',
        );
        results.add({
          'rpm': rpm,
          'elapsed_ms': watch.elapsedMilliseconds,
          'answer': answer.message,
          'used_offline_explanation': answer.usedOfflineExplanation,
        });
      }
      final system = await rootBundle.loadString('assets/ai/system_prompt.txt');
      final request = <String, dynamic>{
        'schema_version': '1.0',
        'request_id': 'native-cancel',
        'question': 'Explain the recorded engine speed in this hypothetical offline replay. The replay clock starts at the sample, so age zero and the reference date are hypothetical assumptions. This is not current vehicle data.',
        'as_of': '2000-01-01',
        'vehicle': {
          'make': null,
          'model': null,
          'year': null,
          'fuel_type': null,
        },
        'rpm': {'value': 917, 'state': 'valid', 'age_s': 0},
        'fuel_pct': {'value': null, 'state': 'unavailable', 'age_s': null},
        'mileage': {'km': null, 'source': 'unknown', 'recorded_at': null},
        'dtc_scan': 'unavailable',
        'dtcs': <dynamic>[],
        'indicators': {
          'mil': 'unknown',
          'oil_pressure_warning': null,
          'overheat_warning': null,
          'brake_warning': null,
        },
        'maintenance': <dynamic>[],
      };
      final prompt = AiContract.renderPrompt(
        AiContract.prepare(request),
        system.trim(),
      );
      final pending = runtime.generate(
        prompt: prompt,
        requestId: 'native-cancel',
      );
      final cancelled = expectLater(
        pending,
        throwsA(anyOf(isA<QwenCancelled>(), isA<PlatformException>())),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await runtime.cancel('native-cancel');
      await cancelled;
      await runtime.unload();
      // Cleanup is serialized behind any cancelled decode; load must work again.
      expect((await runtime.load()).loaded, isTrue);
      final again = await runtime.generate(
        prompt: prompt,
        requestId: 'native-reloaded',
      );
      expect(
        AiContract.checkModelOutput(
          jsonDecode(again) as Map<String, dynamic>,
          AiContract.prepare(request),
        ),
        isNotEmpty,
      );
      binding.reportData = {
        'model_id': 'carcare-rpm-q4-v1',
        'load_ms': loadWatch.elapsedMilliseconds,
        'replays': results,
        'cancel_and_reload': true,
      };
      // The host captures this JSON independently of the integration driver.
      debugPrint('CARCARE_DEVICE_RESULT ${jsonEncode(binding.reportData)}');
    } finally {
      await model.unload();
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
