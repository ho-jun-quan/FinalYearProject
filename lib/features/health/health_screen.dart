import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import 'chat_repository.dart';
import 'ollama_runtime.dart';
import 'qwen_runtime.dart';
import 'recorded_health_screen.dart';
import 'vehicle_health_assistant.dart';

class HealthScreen extends StatefulWidget {
  const HealthScreen({super.key, required this.app});
  final AppController app;
  @override
  State<HealthScreen> createState() => _HealthScreenState();
}

class _HealthScreenState extends State<HealthScreen>
    with WidgetsBindingObserver {
  final _input = TextEditingController();
  final _download = TextEditingController();
  AssistantSummary? _summary;
  QwenRuntimeStatus? _status;
  List<HealthChatMessage> _history = [];
  bool _busy = false;
  String _phase = '';
  String? _notice;
  int _revision = 0;
  int? _owner;
  String? _vehicle;
  bool _urgent = false;
  StreamSubscription<int>? _streamProgress;
  VehicleHealthAssistant get assistant => widget.app.assistant;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.app.addListener(_contextChanged);
    _remember();
    final runtime = assistant.runtime;
    if (runtime is OllamaQwenRuntime) {
      _streamProgress = runtime.progress.listen((characters) {
        if (mounted && _busy) {
          setState(
            () => _phase =
                'Receiving model response… $characters characters. Checking the complete answer before display.',
          );
        }
      });
    }
    unawaited(_load(generate: false));
  }

  void _remember() {
    _owner = widget.app.user?.id;
    _vehicle = widget.app.selectedVehicle?.id;
    _urgent = widget.app.diagnostics.severeFault;
  }

  void _contextChanged() {
    if (_owner != widget.app.user?.id ||
        _vehicle != widget.app.selectedVehicle?.id ||
        _urgent != widget.app.diagnostics.severeFault) {
      ++_revision;
      unawaited(assistant.unload().catchError((Object _) {}));
      _remember();
      _input.clear();
      if (mounted) {
        setState(() {
          _summary = null;
          _history = [];
          _busy = false;
          _notice = 'Vehicle information changed. Generate a new summary to continue.';
        });
      }
      unawaited(_load(generate: false));
    }
  }

  bool get _bound =>
      widget.app.diagnostics.boundOwnerId == _owner &&
      widget.app.diagnostics.boundVehicleId == _vehicle;
  bool get _connected => _bound && widget.app.diagnostics.controller.ready;
  Set<String> get _unsupported => {
    if (_bound && widget.app.diagnostics.controller.rpm?.unsupported == true)
      'rpm',
    if (_bound && widget.app.diagnostics.controller.fuel?.unsupported == true)
      'fuel',
  };
  bool _current(int revision, int owner, String vehicle) =>
      mounted &&
      revision == _revision &&
      owner == widget.app.user?.id &&
      vehicle == widget.app.selectedVehicle?.id;

  Future<void> _load({required bool generate}) async {
    final owner = widget.app.user?.id;
    final vehicle = widget.app.selectedVehicle?.id;
    if (owner == null || vehicle == null) return;
    final revision = ++_revision;
    setState(() {
      _busy = true;
      _phase = generate
          ? 'Checking evidence and preparing the model explanation…'
          : 'Reading saved vehicle information…';
      _notice = null;
    });
    try {
      await assistant.cancel();
      if (!_current(revision, owner, vehicle)) return;
      final summary = await assistant.summarize(
        owner,
        vehicle,
        scannerConnected: _connected,
        urgentWarning: _urgent,
        unsupportedMetrics: _unsupported,
        generate: generate,
      );
      final history = await assistant.history(owner, vehicle);
      final status = await assistant.runtime?.status();
      if (!_current(revision, owner, vehicle)) return;
      setState(() {
        _summary = summary;
        _history = history;
        _status = status;
        _busy = false;
      });
    } catch (error) {
      if (!_current(revision, owner, vehicle)) return;
      setState(() {
        _busy = false;
        _notice = VehicleHealthAssistant.errorMessage(error);
      });
    }
  }

  Future<void> _send() async {
    final owner = widget.app.user?.id;
    final vehicle = widget.app.selectedVehicle?.id;
    if (owner == null ||
        vehicle == null ||
        _busy ||
        _input.text.trim().isEmpty) {
      return;
    }
    final text = _input.text;
    _input.clear();
    final revision = ++_revision;
    setState(() {
      _busy = true;
      _phase = 'Preparing a grounded answer…';
      _notice = null;
    });
    try {
      await assistant.chat(
        owner,
        vehicle,
        text,
        scannerConnected: _connected,
        urgentWarning: _urgent,
        unsupportedMetrics: _unsupported,
      );
      final history = await assistant.history(owner, vehicle);
      if (!_current(revision, owner, vehicle)) return;
      setState(() {
        _history = history;
        _busy = false;
      });
    } catch (error) {
      if (!_current(revision, owner, vehicle)) return;
      setState(() {
        _busy = false;
        _notice = VehicleHealthAssistant.errorMessage(error);
      });
    }
  }

  Future<void> _delete({String? id}) async {
    final owner = widget.app.user?.id;
    final vehicle = widget.app.selectedVehicle?.id;
    if (owner == null || vehicle == null) return;
    final revision = ++_revision;
    setState(() {
      _busy = true;
      _phase = 'Deleting chat history…';
    });
    try {
      if (id == null) {
        await assistant.clearHistory(owner, vehicle);
      } else {
        await assistant.deleteMessage(owner, vehicle, id);
      }
      final history = await assistant.history(owner, vehicle);
      if (!_current(revision, owner, vehicle)) return;
      setState(() {
        _history = history;
        _busy = false;
      });
    } catch (_) {
      if (!_current(revision, owner, vehicle)) return;
      setState(() {
        _busy = false;
        _notice = 'Chat history could not be deleted. Please retry.';
      });
    }
  }

  Future<void> _modelOperation(
    Future<void> Function() task,
    String phase,
  ) async {
    final revision = ++_revision;
    setState(() {
      _busy = true;
      _phase = phase;
      _notice = null;
    });
    try {
      await task();
      final status = await assistant.runtime?.status();
      if (!mounted || revision != _revision) return;
      setState(() {
        _status = status;
        _busy = false;
      });
    } catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _busy = false;
        _notice = VehicleHealthAssistant.errorMessage(error);
      });
    }
  }

  Future<void> _stop() async {
    ++_revision;
    if (mounted) {
      setState(() {
        _busy = false;
        _notice = 'Generation stopped. You can generate again.';
      });
    }
    await assistant.unload();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The Android document picker pauses this activity during an import.
    if (state != AppLifecycleState.resumed &&
        !(_busy && _phase == 'Importing the verified GGUF…')) {
      unawaited(_stop().catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    ++_revision;
    WidgetsBinding.instance.removeObserver(this);
    widget.app.removeListener(_contextChanged);
    unawaited(assistant.unload().catchError((Object _) {}));
    _input.dispose();
    unawaited(_streamProgress?.cancel());
    _download.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final summary = _summary;
    final runtime = assistant.runtime;
    final managed = runtime is ManagedQwenRuntime ? runtime : null;
    final vehicle = widget.app.selectedVehicle;
    return Scaffold(
      appBar: AppBar(title: const Text('AI Health Summary')),
      body: ContentList(
        children: [
          if (vehicle == null)
            const MessageCard(
              'Add or select a vehicle to view its health summary.',
            ),
          if (vehicle != null)
            DropdownButtonFormField<String>(
              key: ValueKey(vehicle.id),
              initialValue: vehicle.id,
              decoration: const InputDecoration(labelText: 'Vehicle'),
              isExpanded: true,
              items: [
                for (final v in widget.app.vehicleList)
                  DropdownMenuItem(
                    value: v.id,
                    child: Text(v.displayName, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (id) async {
                      if (id != null) {
                        try {
                          await widget.app.selectVehicle(id);
                        } catch (error) {
                          if (context.mounted) showError(context, error);
                        }
                      }
                    },
            ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy || vehicle == null
                ? null
                : () => _load(generate: true),
            icon: const Icon(Icons.auto_awesome_outlined),
            label: Text(summary == null ? 'Generate' : 'Generate / Refresh'),
          ),
          if (_busy) ...[
            const LinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(_phase),
            ),
            TextButton(onPressed: _stop, child: const Text('Cancel')),
          ],
          if (_notice != null) MessageCard(_notice!),
          if (summary != null) ...[
            Text(
              'Generated: ${dateText(summary.generatedAt.toLocal())} (local time)',
            ),
            Text(
              'Last valid telemetry: ${summary.context.lastTelemetryAt == null ? 'not recorded' : '${dateText(summary.context.lastTelemetryAt!.toLocal())} (local time)'}',
            ),
            Text(
              _connected
                  ? 'Scanner connected; values below retain their recorded timestamps.'
                  : 'Scanner disconnected · saved history only',
            ),
            const SectionTitle('Health overview'),
            MessageCard(summary.overview),
            Text('Attention level: ${summary.severity}'),
            MessageCard(summary.action),
            if (summary.rpmExplanation != null) ...[
              const SectionTitle('AI explanation of RPM'),
              MessageCard(summary.rpmExplanation!),
              const Text(
                'RPM-only model output. Other summary sections use saved facts and fixed rules.',
              ),
            ],
            if (summary.modelError != null) MessageCard(summary.modelError!),
            const SectionTitle('Observed issues'),
            if (summary.issues.isEmpty)
              const Text(
                'No issue was identified by the available fixed rules. This is not a diagnosis.',
              ),
            for (final issue in summary.issues) MessageCard(issue),
            const SectionTitle('Recorded readings'),
            for (final metric in ['rpm', 'fuel'])
              Builder(
                builder: (context) {
                  final r = summary.context.data[metric] as Map;
                  return Text(
                    '${metric == 'rpm' ? 'Engine RPM' : 'Fuel level'}: ${r['value'] == null ? 'missing' : '${r['value']} ${r['unit']}'} · ${r['state']} · ${r['recorded_at'] ?? 'timestamp missing'}',
                  );
                },
              ),
            Text(
              'Mileage record: ${summary.context.vehicle.estimatedOdometerKm.toStringAsFixed(1)} km (${summary.context.vehicle.mileageEstimated ? 'estimated' : 'manual'}); recording date missing.',
            ),
            const SectionTitle('DTC explanations'),
            if (summary.dtcExplanations.isEmpty)
              const Text(
                'No saved codes to explain. Active status and scan completeness are unknown.',
              ),
            for (final item in summary.dtcExplanations) MessageCard(item),
            const SectionTitle('Maintenance recommendations'),
            if (summary.maintenance.isEmpty)
              const Text(
                'No due item in your saved intervals. Follow the manufacturer service schedule.',
              ),
            for (final item in summary.maintenance) MessageCard(item),
            const SectionTitle('Uncertainty notes'),
            for (final note in summary.uncertainty) Text('• $note'),
          ],
          const SectionTitle('Vehicle chat'),
          const Text(
            'Ask about RPM, fuel, mileage, recorded DTCs or due maintenance. History is saved on this device for this account and vehicle. Only supported RPM questions use the installed model.',
          ),
          for (final message in _history)
            Card(
              child: ListTile(
                title: Text(message.role == 'user' ? 'You' : 'CarCare'),
                subtitle: Text(message.text),
                trailing: IconButton(
                  tooltip: 'Delete message',
                  onPressed: _busy ? null : () => _delete(id: message.id),
                  icon: const Icon(Icons.delete_outline),
                ),
              ),
            ),
          TextField(
            controller: _input,
            maxLength: 512,
            minLines: 1,
            maxLines: 3,
            enabled: !_busy && vehicle != null,
            decoration: const InputDecoration(
              labelText: 'Ask about this vehicle',
              hintText: 'What do my recorded fault codes mean?',
            ),
            onSubmitted: (_) => _send(),
          ),
          Row(
            children: [
              FilledButton.icon(
                onPressed: _busy || vehicle == null ? null : _send,
                icon: const Icon(Icons.send_outlined),
                label: const Text('Send'),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: _busy || vehicle == null ? null : () => _delete(),
                icon: const Icon(Icons.delete_sweep_outlined),
                label: const Text('Clear Chat'),
              ),
            ],
          ),
          const SectionTitle('Model status'),
          Text(
            runtime is OllamaQwenRuntime
                ? 'Development mode · external Ollama server: ${runtime.host}'
                : 'On-device Android GGUF · no internet needed after installation',
          ),
          Text(
            _status == null
                ? 'Status not checked or runtime not configured.'
                : !_status!.supported
                ? (_status!.reason ??
                      'This platform does not support the Android runtime.')
                : '${_status!.loaded
                      ? 'Loaded'
                      : _status!.installed
                      ? 'Installed; not loaded'
                      : 'Model not installed'} · Task 3 RPM model',
          ),
          if (_status?.freeBytes != null)
            Text(
              'Free model storage: ${(_status!.freeBytes! / 1048576).floor()} MB; installation needs about 388 MiB.',
            ),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: _busy || runtime == null
                    ? null
                    : () => _modelOperation(() async {
                        await runtime.status();
                      }, 'Checking model status…'),
                child: const Text('Check status'),
              ),
              OutlinedButton(
                onPressed: _busy || runtime == null
                    ? null
                    : () => _modelOperation(() async {
                        await runtime.load();
                      }, 'Loading model…'),
                child: const Text('Load model'),
              ),
              OutlinedButton(
                onPressed: _busy || runtime == null
                    ? null
                    : () =>
                          _modelOperation(assistant.unload, 'Unloading model…'),
                child: const Text('Unload model'),
              ),
              if (managed != null)
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _modelOperation(() async {
                          await managed.install();
                        }, 'Installing bundled model…'),
                  child: const Text('Install bundled model'),
                ),
              if (managed != null)
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _modelOperation(() async {
                          await assistant.unload();
                          await managed.importModel();
                        }, 'Importing the verified GGUF…'),
                  child: const Text('Import GGUF'),
                ),
            ],
          ),
          if (managed != null)
            ExpansionTile(
              title: const Text('Download the verified model'),
              children: [
                const Text(
                  'Use the HTTPS location supplied with the Task 3 model. Downloads and imports must match its SHA-256; other model files are rejected.',
                ),
                TextField(
                  controller: _download,
                  decoration: const InputDecoration(
                    labelText: 'HTTPS model URL',
                  ),
                  enabled: !_busy,
                ),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _modelOperation(() async {
                          await assistant.unload();
                          await managed.downloadModel(
                            Uri.parse(_download.text.trim()),
                          );
                        }, 'Downloading and verifying model…'),
                  child: const Text('Download model'),
                ),
              ],
            ),
          TextButton(
            onPressed: _busy
                ? null
                : () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => RecordedHealthScreen(app: widget.app),
                    ),
                  ),
            child: const Text('Recorded RPM replay and facts'),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
