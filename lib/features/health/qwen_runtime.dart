import 'dart:async';

import 'package:flutter/services.dart';

class QwenRuntimeStatus {
  const QwenRuntimeStatus({
    required this.supported,
    required this.loaded,
    this.modelId,
    this.reason,
    this.installed = false,
    this.freeBytes,
    this.requiredBytes = 406196128,
    this.deviceModel,
  });
  final bool supported;
  final bool loaded;
  final String? modelId;
  final String? reason;
  final bool installed;
  final int? freeBytes;
  final int requiredBytes;
  final String? deviceModel;
}

abstract interface class DisposableQwenRuntime implements QwenRuntime {
  Future<void> dispose();
}

abstract interface class ManagedQwenRuntime implements DisposableQwenRuntime {
  Future<QwenRuntimeStatus> install();
  Future<QwenRuntimeStatus> importModel();
  Future<QwenRuntimeStatus> downloadModel(Uri url);
}

abstract interface class QwenRuntime {
  Future<QwenRuntimeStatus> status();
  Future<QwenRuntimeStatus> load();
  Future<String> generate({
    required String prompt,
    required String requestId,
    int maxTokens = 128,
  });
  Future<void> cancel([String? requestId]);
  Future<void> unload();
}

class QwenCancelled implements Exception {
  const QwenCancelled();
}

/// Only small prompts and complete answers cross the channel. Kotlin streams
/// the GGUF asset to verified app-private storage and owns all native memory.
class MethodChannelQwenRuntime implements ManagedQwenRuntime {
  MethodChannelQwenRuntime({
    MethodChannel? channel,
    this.timeout = const Duration(seconds: 90),
    this.cleanupTimeout = const Duration(seconds: 5),
  }) : channel = channel ?? const MethodChannel('carcare/qwen');
  final MethodChannel channel;
  final Duration timeout;
  final Duration cleanupTimeout;
  int _generation = 0;
  String? _activeRequest;
  bool _mayHaveNativeResources = false;

  QwenRuntimeStatus _status(Map<dynamic, dynamic> value) => QwenRuntimeStatus(
    supported: value['supported'] == true || value['loaded'] == true,
    loaded: value['loaded'] == true,
    modelId: value['modelId'] as String?,
    reason: value['reason'] as String?,
    installed: value['installed'] == true || value['loaded'] == true,
    freeBytes: (value['freeBytes'] as num?)?.toInt(),
    deviceModel: value['deviceModel'] as String?,
  );

  @override
  Future<QwenRuntimeStatus> status() async {
    try {
      return _status(
        await channel
                .invokeMapMethod<dynamic, dynamic>('status')
                .timeout(cleanupTimeout) ??
            {},
      );
    } on MissingPluginException {
      return const QwenRuntimeStatus(supported: false, loaded: false);
    } on PlatformException {
      return const QwenRuntimeStatus(supported: false, loaded: false);
    } on TimeoutException {
      return const QwenRuntimeStatus(
        supported: false,
        loaded: false,
        reason: 'Model status check timed out.',
      );
    }
  }

  @override
  Future<QwenRuntimeStatus> install() async {
    _mayHaveNativeResources = true;
    await channel
        .invokeMethod<void>('install')
        .timeout(
          timeout,
          onTimeout: () {
            unawaited(cancel());
            throw TimeoutException('Model installation timed out.');
          },
        );
    return status();
  }

  @override
  Future<QwenRuntimeStatus> importModel() async {
    _mayHaveNativeResources = true;
    await channel
        .invokeMethod<void>('importModel')
        .timeout(
          const Duration(minutes: 10),
          onTimeout: () {
            unawaited(cancel());
            throw TimeoutException('Model import timed out.');
          },
        );
    return status();
  }

  @override
  Future<QwenRuntimeStatus> downloadModel(Uri url) async {
    if (url.scheme != 'https' || url.host.isEmpty || url.userInfo.isNotEmpty) {
      throw ArgumentError(
        'Use an HTTPS model download URL without credentials.',
      );
    }
    _mayHaveNativeResources = true;
    try {
      await channel
          .invokeMethod<void>('downloadModel', {'url': url.toString()})
          .timeout(const Duration(minutes: 10));
      return await status();
    } on TimeoutException {
      await cancel();
      rethrow;
    }
  }

  @override
  Future<void> dispose() => unload();

  @override
  Future<QwenRuntimeStatus> load() async {
    final generation = _generation;
    _mayHaveNativeResources = true;
    final response = await channel
        .invokeMapMethod<dynamic, dynamic>('load')
        .timeout(
          timeout,
          onTimeout: () {
            unawaited(cancel());
            throw TimeoutException(
              'Offline explanation preparation took too long',
            );
          },
        );
    if (generation != _generation) throw const QwenCancelled();
    return _status(response ?? {});
  }

  @override
  Future<String> generate({
    required String prompt,
    required String requestId,
    int maxTokens = 128,
  }) async {
    if (maxTokens < 1 || maxTokens > 128 || requestId.isEmpty) {
      throw ArgumentError('Invalid explanation request');
    }
    if (_activeRequest != null) await cancel(_activeRequest);
    final generation = ++_generation;
    _activeRequest = requestId;
    _mayHaveNativeResources = true;
    try {
      final response = await channel
          .invokeMapMethod<dynamic, dynamic>('generate', {
            'prompt': prompt,
            'maxTokens': maxTokens,
            'requestId': requestId,
          })
          .timeout(
            timeout,
            onTimeout: () {
              unawaited(cancel(requestId));
              throw TimeoutException('Offline explanation took too long');
            },
          );
      if (generation != _generation || _activeRequest != requestId) {
        throw const QwenCancelled();
      }
      if (response == null ||
          response['requestId'] != requestId ||
          response['text'] is! String) {
        throw const FormatException('Mismatched explanation response');
      }
      return response['text'] as String;
    } finally {
      if (_activeRequest == requestId) _activeRequest = null;
    }
  }

  @override
  Future<void> cancel([String? requestId]) async {
    if (requestId != null && _activeRequest != requestId) return;
    final active = requestId ?? _activeRequest;
    _generation++;
    _activeRequest = null;
    if (!_mayHaveNativeResources) return;
    try {
      await channel
          .invokeMethod<void>(
            'cancel',
            active == null ? null : {'requestId': active},
          )
          .timeout(cleanupTimeout);
    } on TimeoutException {
      // IDs are already invalidated; the native cancellation still proceeds.
    } on MissingPluginException {
      // The deterministic feature remains available on unsupported platforms.
    } on PlatformException {
      // A stopped worker may already have released this request.
    }
  }

  @override
  Future<void> unload() async {
    await cancel();
    if (!_mayHaveNativeResources) return;
    try {
      await channel.invokeMethod<void>('unload').timeout(cleanupTimeout);
      _mayHaveNativeResources = false;
    } on TimeoutException {
      // Queued native cleanup still owns and releases its resources. Navigation
      // and account changes must not wait for an occupied inference worker.
    } on MissingPluginException {
      // No runtime was loaded.
      _mayHaveNativeResources = false;
    } on PlatformException {
      // The native lifecycle still owns cleanup if a worker is stopping.
    }
  }
}
