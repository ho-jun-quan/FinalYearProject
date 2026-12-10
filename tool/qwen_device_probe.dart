import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/health/ollama_runtime.dart';
import 'package:carcare_mobileapp/features/health/vehicle_chat_contract.dart';
import 'package:carcare_mobileapp/features/health/qwen_health_model.dart';
import 'package:carcare_mobileapp/features/health/qwen_runtime.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// Standalone diagnostic entrypoint when a wireless VM-service tunnel is blocked.
// No login, customer database, Bluetooth session or vehicle records are opened.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const MaterialApp(
      home: Scaffold(
        body: Center(child: Text('Validating the offline RPM model…')),
      ),
    ),
  );
  final runtime = MethodChannelQwenRuntime(timeout: const Duration(minutes: 3));
  final report = <String, dynamic>{
    'model_id': 'carcare-vehicle-chat-q4-v1',
    'passed': false,
    'build_mode': const bool.fromEnvironment('dart.vm.product')
        ? 'release'
        : const bool.fromEnvironment('dart.vm.profile')
        ? 'profile'
        : 'debug',
    'baseline_resident_bytes': ProcessInfo.currentRss,
  };
  final model = QwenHealthModel(runtime: runtime);
  try {
    final watch = Stopwatch()..start();
    final status = await runtime.status();
    report['device'] = status.deviceModel;
    report['installed_before_run'] = status.installed;
    if (status.deviceModel != 'Pixel 6') {
      throw StateError('Use the physical Pixel 6 for this benchmark');
    }
    if (!status.supported) {
      throw StateError('Unsupported native runtime');
    }
    if (!(await runtime.load()).loaded) throw StateError('Model did not load');
    report['load_ms'] = watch.elapsedMilliseconds;
    report['loaded_resident_bytes'] = ProcessInfo.currentRss;
    final results = <Map<String, dynamic>>[];
    for (final rpm in <double>[917, 0, 2114.75]) {
      watch.reset();
      final answer = await model.explainRecordedRpm(
        telemetry: [
          TelemetrySample(
            id: 'device-probe',
            vehicleId: 'synthetic-test',
            metric: 'rpm',
            value: rpm,
            unit: 'rpm',
            timestamp: DateTime.now().subtract(const Duration(days: 1)),
          ),
        ],
        faults: [],
      );
      if (!answer.isRecordedReplay ||
          (rpm != 0 && !answer.usedOfflineExplanation) ||
          !answer.message.contains('health')) {
        throw StateError('RPM $rpm fell back: ${answer.message}');
      }
      results.add({
        'rpm': rpm,
        'elapsed_ms': watch.elapsedMilliseconds,
        'answer': answer.message,
        'used_offline_explanation': answer.usedOfflineExplanation,
        'degraded': answer.degraded,
        'resident_bytes': ProcessInfo.currentRss,
      });
      report['replays'] = results;
    }
    final system = await rootBundle.loadString('assets/ai/system_prompt.txt');
    final context = <String, Object?>{
      'references': <Map<String, Object?>>[],
      'readings': {
        'rpm': {
          'value': 0,
          'state': 'recorded',
          'unit': 'rpm',
          'recorded_at': null,
        },
      },
      'scan_status': 'unknown',
      'urgent_warning': false,
    };
    const question = 'Explain my recorded RPM.';
    final expected = VehicleChatContract.resolve(question, context);
    final prompt = QwenChatTemplate.format([
      LlmMessage('system', system.trim()),
      LlmMessage(
        'user',
        jsonEncode({
          'contract': VehicleChatContract.version,
          'context': context,
          'question': question,
        }),
      ),
    ]);
    var cancelled = false;
    final pending = runtime
        .generate(prompt: prompt, requestId: 'probe-cancel')
        .then<void>(
          (_) => throw StateError('Cancelled output was returned'),
          onError: (Object error) {
            if (error is QwenCancelled || error is PlatformException) {
              cancelled = true;
            } else {
              throw error;
            }
          },
        );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await runtime.cancel('probe-cancel');
    await pending;
    if (!cancelled) throw StateError('Cancellation was not observed');
    await runtime.unload();
    watch.reset();
    if (!(await runtime.load()).loaded) throw StateError('Reload failed');
    report['cached_reload_ms'] = watch.elapsedMilliseconds;
    final again = await runtime.generate(
      prompt: prompt,
      requestId: 'probe-reload',
    );
    VehicleChatContract.validate(
      jsonDecode(again) as Map<String, dynamic>,
      expected,
      context,
    );
    report['cancel_and_reload'] = true;
    report['max_resident_bytes'] = ProcessInfo.maxRss;
    report['passed'] = true;
  } catch (error, stack) {
    report['error'] = error.toString();
    report['stack'] = stack.toString();
  } finally {
    await model.unload();
    report['completed_at'] = DateTime.now().toUtc().toIso8601String();
    await File('${Directory.systemTemp.path}/carcare-qwen-device-result.json')
        .writeAsString(jsonEncode(report), flush: true);
    debugPrint('CARCARE_DEVICE_RESULT ${jsonEncode(report)}');
    runApp(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Text(
              report['passed'] == true ? 'Offline RPM model validation passed' : 'Offline RPM model validation failed. See the local diagnostic report.',
            ),
          ),
        ),
      ),
    );
  }
}
