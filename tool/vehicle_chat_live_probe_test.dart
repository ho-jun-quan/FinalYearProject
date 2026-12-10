// Explicit opt-in smoke test: run a localhost llama-server with the bundled
// GGUF, then `flutter test --no-pub tool/vehicle_chat_live_probe_test.dart`.
import 'dart:convert';
import 'dart:io';

import 'package:carcare_mobileapp/features/health/qwen_health_model.dart';
import 'package:carcare_mobileapp/features/health/qwen_runtime.dart';
import 'package:carcare_mobileapp/features/health/vehicle_chat_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class _LocalRuntime implements QwenRuntime {
  @override
  Future<QwenRuntimeStatus> status() async => const QwenRuntimeStatus(
    supported: true,
    loaded: true,
    modelId: VehicleChatContract.modelId,
  );
  @override
  Future<QwenRuntimeStatus> load() => status();
  @override
  Future<String> generate({
    required String prompt,
    required String requestId,
    int maxTokens = 128,
  }) async {
    final source = File('android/app/src/main/cpp/carcare_qwen.cpp')
        .readAsStringSync();
    final grammar = RegExp(r'R"gbnf\(([\s\S]*?)\)gbnf"')
        .firstMatch(source)![1]!;
    final response = await http
        .post(
          Uri.parse('http://127.0.0.1:18763/completion'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'prompt': prompt,
            'grammar': grammar,
            'n_predict': maxTokens,
            'temperature': 0,
            'cache_prompt': false,
            'stream': false,
          }),
        )
        .timeout(const Duration(seconds: 90));
    if (response.statusCode != 200) throw StateError('Local inference failed');
    final body = jsonDecode(response.body) as Map;
    if (body['stopped_limit'] == true) {
      throw const FormatException('Truncated output');
    }
    return body['content'] as String;
  }

  @override
  Future<void> cancel([String? requestId]) async {}
  @override
  Future<void> unload() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // This is explicitly a live probe, not a widget test using Flutter's mocked
  // HTTP client. The server is bound only to loopback.
  HttpOverrides.global = null;
  final reports = <Map<String, Object?>>[];
  QwenHealthModel model() => QwenHealthModel(
    runtime: _LocalRuntime(),
    readAsset: (path) => File(path).readAsString(),
  );
  Future<VehicleChatAnswer> probe(
    String name,
    String question, {
    Map<String, Object?> context = const {},
    List<String> history = const [],
  }) async {
    final result = await model().answer(
      question: question,
      context: context,
      previousQuestions: history,
    );
    reports.add({
      'probe': name,
      'generated': result.generated,
      'failure_code': result.failureCode,
      'answer': result.text,
    });
    return result;
  }

  tearDownAll(() {
    File('build/model-update/guarded-live-inference.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(reports)}\n',
    );
    expect(
      reports.any((row) => row['generated'] == true),
      isTrue,
      reason: 'At least one answer must actually use the new weights',
    );
  });
  test(
    'actual weights: DTC definition is grounded or safely replaced',
    () async {
      final result = await probe('dtc-definition', 'Explain B0006.');
      expect(
        result.text,
        contains('Driver Frontal Deployment Loop Short to Ground'),
      );
      expect(result.text, contains('does not prove a current vehicle fault'));
    },
  );
  test(
    'actual weights: follow-up causes preserve topic and uncertainty',
    () async {
      final result = await probe(
        'dtc-follow-up',
        'What causes it?',
        history: ['Explain B0006.'],
      );
      expect(result.text, contains('Chafed wiring contacting metal'));
      expect(result.text, contains('not a confirmed failed part'));
    },
  );
  test('actual weights: PID definition is grounded', () async {
    final result = await probe('pid-definition', 'Explain mode 01 PID 07.');
    expect(result.text, contains('Long term fuel trim'));
    expect(result.text, contains('does not prove a current vehicle fault'));
  });
  test('actual weights: zero RPM remains a recorded zero', () async {
    final result = await probe(
      'recorded-zero-rpm',
      'Explain my recorded RPM.',
      context: {
        'readings': {
          'rpm': {
            'value': 0,
            'unit': 'rpm',
            'state': 'recorded',
            'recorded_at': null,
          },
        },
      },
    );
    expect(result.text, contains('Recorded rpm: 0 rpm'));
    expect(result.text, contains('timestamp unavailable'));
  });
  test(
    'actual weights: stale RPM cannot be presented as a current value',
    () async {
      final result = await probe(
        'stale-rpm',
        'Explain my recorded RPM.',
        context: {
          'readings': {
            'rpm': {
              'value': 820,
              'unit': 'rpm',
              'state': 'stale',
              'recorded_at': '2026-11-03T12:00:00.000Z',
            },
          },
        },
      );
      expect(result.text, contains('RPM is stale'));
      expect(result.text, isNot(contains('820 rpm')));
    },
  );
}
