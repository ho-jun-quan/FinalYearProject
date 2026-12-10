import 'dart:convert';
import 'dart:io';

import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/health/qwen_health_model.dart';
import 'package:carcare_mobileapp/features/health/qwen_runtime.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Run on an unlocked Pixel 6. flutter test uses debug mode; the standalone
/// tool/qwen_device_probe.dart entrypoint can also be built in profile mode.
/// This test neither opens the customer DB
/// nor changes network/scanner settings. Keep airplane mode enabled manually
/// for a separate offline run. Do not uninstall/clear an existing customer app.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Pixel 6 local startup, RAM and response latency', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('Pixel 6 AI benchmark'))),
    );
    final runtime = MethodChannelQwenRuntime(
      timeout: const Duration(minutes: 3),
    );
    final status = await runtime.status();
    expect(
      status.deviceModel,
      'Pixel 6',
      reason: 'This benchmark must run on the requested physical hardware.',
    );
    expect(status.supported, isTrue, reason: status.reason);
    final before = ProcessInfo.currentRss;
    final watch = Stopwatch()..start();
    expect((await runtime.load()).loaded, isTrue);
    final startup = watch.elapsedMilliseconds;
    final loaded = ProcessInfo.currentRss;
    final model = QwenHealthModel(runtime: runtime);
    final responses = <Map<String, Object?>>[];
    try {
      for (final rpm in [917.0, 2114.75, 820.0]) {
        watch
          ..reset()
          ..start();
        final result = await model.explainRecordedRpm(
          telemetry: [
            TelemetrySample(
              id: 'benchmark',
              vehicleId: 'synthetic',
              metric: 'rpm',
              value: rpm,
              unit: 'rpm',
              timestamp: DateTime.now().subtract(const Duration(days: 1)),
            ),
          ],
          faults: [],
        );
        expect(result.usedOfflineExplanation, isTrue, reason: result.message);
        responses.add({
          'rpm': rpm,
          'latency_ms': watch.elapsedMilliseconds,
          'resident_bytes': ProcessInfo.currentRss,
          'model_used': result.modelId,
        });
      }
      await model.unload();
      watch
        ..reset()
        ..start();
      expect((await runtime.load()).loaded, isTrue);
      binding.reportData = {
        'device': status.deviceModel,
        'runtime': 'local-llama.cpp',
        'model': 'carcare-vehicle-chat-q4-v1',
        'installed_before_run': status.installed,
        'startup_ms': startup,
        'cached_reload_ms': watch.elapsedMilliseconds,
        'baseline_resident_bytes': before,
        'loaded_resident_bytes': loaded,
        'peak_resident_bytes': ProcessInfo.maxRss,
        'responses': responses,
        'completed_at': DateTime.now().toUtc().toIso8601String(),
      };
      debugPrint('CARCARE_PIXEL6_BENCHMARK ${jsonEncode(binding.reportData)}');
    } finally {
      await model.unload();
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
