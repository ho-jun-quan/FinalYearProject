import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'qwen_runtime.dart';

class LlmMessage {
  const LlmMessage(this.role, this.content);
  final String role;
  final String content;
  Map<String, String> toJson() => {'role': role, 'content': content};
}

/// Only the verified Qwen export supports this exact role/delimiter template.
abstract final class QwenChatTemplate {
  static String format(List<LlmMessage> messages) {
    if (messages.isEmpty || messages.first.role != 'system') {
      throw const FormatException('A system role is required');
    }
    final buffer = StringBuffer();
    for (final message in messages) {
      if (!{'system', 'user', 'assistant'}.contains(message.role) ||
          message.content.contains('<|') ||
          message.content.contains('|>')) {
        throw const FormatException('Reserved role or delimiter');
      }
      buffer.write(
        '<|im_start|>${message.role}\n${message.content.trim()}<|im_end|>\n',
      );
    }
    buffer.write('<|im_start|>assistant\n');
    return buffer.toString();
  }

  static List<LlmMessage> parse(String prompt) {
    final matches = RegExp(
      r'<\|im_start\|>(system|user|assistant)\n([\s\S]*?)<\|im_end\|>\n',
    ).allMatches(prompt);
    final messages = matches.map((m) => LlmMessage(m[1]!, m[2]!)).toList();
    if (messages.isEmpty || format(messages) != prompt) {
      throw const FormatException('Unsupported trained chat template');
    }
    return messages;
  }
}

/// An external development server. Ollama does not run inside Flutter/Android.
class OllamaQwenRuntime implements DisposableQwenRuntime {
  static const modelSha256 =
      'b000353794020935c052d3df7bd823e7a2d0f9fe2e1676fca0a54be6fb2cc1f6';
  static const chatTemplate =
      '{{ range .Messages }}<|im_start|>{{ .Role }}\n{{ .Content }}<|im_end|>\n{{ end }}<|im_start|>assistant\n';
  OllamaQwenRuntime({
    required this.host,
    required this.model,
    http.Client? client,
    this.timeout = const Duration(seconds: 90),
  }) : _providedClient = client {
    if (!{'http', 'https'}.contains(host.scheme) ||
        host.host.isEmpty ||
        host.userInfo.isNotEmpty ||
        (host.path.isNotEmpty && host.path != '/')) {
      throw ArgumentError('Use an Ollama server origin without credentials.');
    }
    if (model.trim().isEmpty) {
      throw ArgumentError('Configure the fine-tuned Ollama model name.');
    }
  }
  final Uri host;
  final String model;
  final http.Client? _providedClient;
  final Duration timeout;
  http.Client? _active;
  int _generation = 0;
  bool _loaded = false;
  bool _verified = false;
  bool _disposed = false;
  String? _activeRequestId;
  final _progress = StreamController<int>.broadcast();
  Stream<int> get progress => _progress.stream;

  Uri _url(String path) =>
      host.replace(path: path, query: null, fragment: null);
  Future<Map<String, dynamic>> _show() async {
    if (_disposed) throw StateError('Runtime disposed');
    final client = _providedClient ?? http.Client();
    try {
      final response = await client
          .post(
            _url('/api/show'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'model': model}),
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode != 200 || response.bodyBytes.length > 262144) {
        throw StateError('Ollama model is missing or server is unreachable.');
      }
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final template = body['template'] as String? ?? '';
      final info = body['model_info'] as Map? ?? {};
      final modelfile = body['modelfile'] as String? ?? '';
      if (template.replaceAll('\r\n', '\n') != chatTemplate ||
          info['general.architecture'] != 'qwen2' ||
          !RegExp(
            '^FROM [^\\r\\n]*sha256[-:]$modelSha256\\s*\$',
            multiLine: true,
          ).hasMatch(modelfile)) {
        throw const FormatException(
          'Ollama model does not support the trained Qwen ChatML template.',
        );
      }
      _verified = true;
      return body;
    } finally {
      if (_providedClient == null) client.close();
    }
  }

  @override
  Future<QwenRuntimeStatus> status() async {
    try {
      await _show();
      return QwenRuntimeStatus(
        supported: true,
        installed: true,
        loaded: _loaded,
        modelId: 'carcare-rpm-q4-v1',
        reason: 'ollama_development_server',
      );
    } catch (_) {
      _verified = _loaded = false;
      return const QwenRuntimeStatus(
        supported: false,
        loaded: false,
        reason: 'Ollama is unreachable, the model is missing, or its template is incompatible.',
      );
    }
  }

  @override
  Future<QwenRuntimeStatus> load() async {
    final generation = _generation;
    final result = await status();
    if (!result.supported) throw StateError(result.reason!);
    if (generation != _generation) throw const QwenCancelled();
    final client = _providedClient ?? http.Client();
    _active = client;
    try {
      final response = await client
          .post(
            _url('/api/chat'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'model': model,
              'messages': [],
              'stream': false,
              'keep_alive': '5m',
            }),
          )
          .timeout(timeout);
      if (generation != _generation) throw const QwenCancelled();
      if (response.statusCode != 200 ||
          response.bodyBytes.length > 16384 ||
          (jsonDecode(response.body) as Map)['done'] != true) {
        throw StateError('Ollama could not load the model.');
      }
      _loaded = true;
    } finally {
      if (identical(_active, client)) _active = null;
      if (_providedClient == null) client.close();
    }
    return const QwenRuntimeStatus(
      supported: true,
      installed: true,
      loaded: true,
      modelId: 'carcare-rpm-q4-v1',
    );
  }

  /// Streams transport deltas. Callers must buffer and guard complete JSON before
  /// displaying generated advice; unsafe token fragments are never trusted.
  Stream<String> streamChat(List<LlmMessage> messages, {int maxTokens = 128}) =>
      _streamChat(messages, ++_generation, maxTokens);

  Stream<String> _streamChat(
    List<LlmMessage> messages,
    int generation,
    int maxTokens,
  ) async* {
    if (_disposed || generation != _generation) throw const QwenCancelled();
    QwenChatTemplate.format(messages);
    if (!_verified || !_loaded) await load();
    if (generation != _generation) throw const QwenCancelled();
    if (maxTokens < 1 || maxTokens > 128) {
      throw ArgumentError('Invalid token budget.');
    }
    final client = _providedClient ?? http.Client();
    _active = client;
    var bytes = 0;
    var done = false;
    var characters = 0;
    final watch = Stopwatch()..start();
    try {
      final request = http.Request('POST', _url('/api/chat'))
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode({
          'model': model,
          'messages': messages.map((m) => m.toJson()).toList(),
          'stream': true,
          'format': {
            'type': 'object',
            'properties': {
              'explanation': {'type': 'string'},
            },
            'required': ['explanation'],
            'additionalProperties': false,
          },
          'options': {
            'temperature': 0,
            'num_predict': maxTokens,
            'num_ctx': 2048,
          },
          'keep_alive': '5m',
        });
      final response = await client.send(request).timeout(timeout);
      if (response.statusCode != 200) {
        throw StateError('Ollama inference failed (${response.statusCode}).');
      }
      final lines = response.stream
          .map((chunk) {
            bytes += chunk.length;
            if (bytes > 16384 || watch.elapsed > timeout) {
              throw const FormatException(
                'Ollama response exceeded its budget.',
              );
            }
            return chunk;
          })
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .timeout(timeout);
      await for (final line in lines) {
        if (generation != _generation) throw const QwenCancelled();
        if (watch.elapsed > timeout) {
          throw TimeoutException('Ollama inference timed out.');
        }
        if (line.trim().isEmpty) continue;
        final event = jsonDecode(line) as Map<String, dynamic>;
        if (event['error'] != null) {
          throw StateError('Ollama inference failed.');
        }
        final delta = (event['message'] as Map?)?['content'];
        if (delta is String && delta.isNotEmpty) {
          characters += delta.length;
          _progress.add(characters);
          yield delta;
        }
        if (event['done'] == true) {
          done = true;
          break;
        }
      }
      if (!done) throw const FormatException('Incomplete Ollama response.');
    } finally {
      if (identical(_active, client)) _active = null;
      if (_providedClient == null) client.close();
    }
  }

  @override
  Future<String> generate({
    required String prompt,
    required String requestId,
    int maxTokens = 128,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(requestId)) {
      throw ArgumentError('Invalid request ID.');
    }
    if (_activeRequestId != null) await cancel(_activeRequestId);
    _activeRequestId = requestId;
    final result = StringBuffer();
    try {
      await for (final delta in streamChat(
        QwenChatTemplate.parse(prompt),
        maxTokens: maxTokens,
      )) {
        result.write(delta);
      }
      if (_activeRequestId != requestId) throw const QwenCancelled();
      return result.toString();
    } finally {
      if (_activeRequestId == requestId) _activeRequestId = null;
    }
  }

  @override
  Future<void> cancel([String? requestId]) async {
    if (requestId != null && requestId != _activeRequestId) return;
    _generation++;
    _activeRequestId = null;
    _active?.close();
    _active = null;
  }

  @override
  Future<void> unload() async {
    await cancel();
    if (!_loaded) return;
    _loaded = false;
    final client = _providedClient ?? http.Client();
    try {
      await client
          .post(
            _url('/api/generate'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'model': model, 'keep_alive': 0}),
          )
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      /* Remote cleanup can fail when the development host is off. */
    } finally {
      if (_providedClient == null) client.close();
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    await unload();
    _disposed = true;
    await _progress.close();
  }
}

QwenRuntime configuredQwenRuntime() {
  const mode = String.fromEnvironment(
    'CARCARE_AI_RUNTIME',
    defaultValue: 'local',
  );
  if (mode == 'ollama' && kDebugMode) {
    return OllamaQwenRuntime(
      host: Uri.parse(
        const String.fromEnvironment(
          'CARCARE_OLLAMA_HOST',
          defaultValue: 'http://10.0.2.2:11434',
        ),
      ),
      model: const String.fromEnvironment(
        'CARCARE_OLLAMA_MODEL',
        defaultValue: 'carcare-rpm-q4-v1',
      ),
    );
  }
  return MethodChannelQwenRuntime();
}
