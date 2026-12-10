import 'package:carcare_mobileapp/l10n/locale_controller.dart';

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import 'chat_repository.dart';
import 'ollama_runtime.dart';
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
  AssistantSummary? _summary;
  List<HealthChatMessage> _history = [];
  final _chatContexts = <(int, String)>{};
  bool _busy = false;
  String _phase = '';
  String? _notice;
  int _revision = 0;
  int? _owner;
  String? _vehicle;
  bool _urgent = false;
  Future<void>? _pendingUnload;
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
    _owner = widget.app.ownerId;
    _vehicle = widget.app.selectedVehicle?.id;
    _urgent = widget.app.diagnostics.severeFault;
    if (_vehicle != null) _chatContexts.add((_owner!, _vehicle!));
  }

  void _contextChanged() {
    if (_owner != widget.app.ownerId ||
        _vehicle != widget.app.selectedVehicle?.id ||
        _urgent != widget.app.diagnostics.severeFault) {
      ++_revision;
      unawaited(_unloadModel());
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
      owner == widget.app.ownerId &&
      vehicle == widget.app.selectedVehicle?.id;

  Future<void> _load({required bool generate}) async {
    final owner = widget.app.ownerId;
    final vehicle = widget.app.selectedVehicle?.id;
    if (vehicle == null) return;
    final revision = ++_revision;
    setState(() {
      if (generate) _summary = null;
      _busy = true;
      _phase = generate
          ? 'Checking evidence and preparing the model explanation…'
          : 'Reading saved vehicle information…';
      _notice = null;
    });
    try {
      await _pendingUnload;
      if (!_current(revision, owner, vehicle)) return;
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
      if (!_current(revision, owner, vehicle)) return;
      final runtime = generate ? null : assistant.runtime;
      setState(() {
        _summary = summary;
        _history = history;
        _busy = runtime != null;
        if (runtime != null) _phase = 'Loading model…';
        if (generate && summary.modelResponse == null) {
          _notice = summary.modelError ?? 'No AI summary was generated. Try again or review the recorded details.';
        }
      });
      if (runtime != null) {
        final status = await runtime.status();
        if (!_current(revision, owner, vehicle)) return;
        if (status.supported && !status.loaded) await runtime.load();
        if (!_current(revision, owner, vehicle)) return;
        setState(() => _busy = false);
      }
    } catch (error) {
      if (!_current(revision, owner, vehicle)) return;
      setState(() {
        _busy = false;
        _notice = VehicleHealthAssistant.errorMessage(error);
      });
    }
  }

  Future<void> _send() async {
    final owner = widget.app.ownerId;
    final vehicle = widget.app.selectedVehicle?.id;
    if (vehicle == null || _busy || _input.text.trim().isEmpty) {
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
      await _pendingUnload;
      if (!_current(revision, owner, vehicle)) return;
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

  Future<void> _unloadModel() => _pendingUnload ??= assistant
      .unload()
      .catchError((Object _) {})
      .whenComplete(() {
        _pendingUnload = null;
      });

  Future<void> _stop() async {
    ++_revision;
    if (mounted) {
      setState(() {
        _busy = false;
        _notice = 'Generation stopped. You can generate again.';
      });
    }
    await _unloadModel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      unawaited(_stop());
    }
  }

  @override
  void dispose() {
    ++_revision;
    WidgetsBinding.instance.removeObserver(this);
    widget.app.removeListener(_contextChanged);
    unawaited(_unloadModel());
    // Unload invalidates pending answers synchronously. Queue the clears now,
    // rather than waiting for native cleanup, so a reopened page starts fresh.
    for (final (owner, vehicle) in _chatContexts) {
      unawaited(
        assistant.chats.clear(owner, vehicle).catchError((Object _) {}),
      );
    }
    _input.dispose();
    unawaited(_streamProgress?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final summary = _summary;
    final modelResponse = summary?.modelResponse;
    final vehicle = widget.app.selectedVehicle;
    return Scaffold(
      appBar: AppBar(title: const LocalizedText('AI Health Summary')),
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
              decoration: InputDecoration(
                labelText: CarCareLocale.text('Vehicle'),
              ),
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
            onPressed: _busy || vehicle == null || _urgent
                ? null
                : () => _load(generate: true),
            icon: const Icon(Icons.auto_awesome_outlined),
            label: LocalizedText(
              modelResponse == null ? 'Generate' : 'Generate / Refresh',
            ),
          ),
          if (_busy) ...[
            const LinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: LocalizedText(_phase),
            ),
            TextButton(onPressed: _stop, child: const LocalizedText('Cancel')),
          ],
          if (_notice != null) MessageCard(_notice!),
          if (summary?.severity == 'urgent') MessageCard(summary!.action),
          if (summary != null && modelResponse != null) ...[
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
            const SectionTitle('CarCare response'),
            if (CarCareLocale.locale.languageCode == 'ms')
              Text(CarCareLocale.messages.healthTranslationUnavailable),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: SelectableText(
                  modelResponse,
                  key: const ValueKey('health_narrative'),
                  style: Theme.of(context).textTheme.bodyLarge
                      ?.copyWith(height: 1.5),
                ),
              ),
            ),
            const LocalizedText(
              'Based on recorded readings and local fault-code explanations.',
            ),
          ],
          const SectionTitle('Vehicle chat'),
          Text(
            CarCareLocale.locale.languageCode == 'ms'
                ? 'Tanya tentang RPM, bahan api, perbatuan, kod DTC, PID atau penyelenggaraan. Model sembang kenderaan menerangkan bukti dan rujukan yang dibekalkan. Sejarah sembang dikosongkan apabila anda meninggalkan halaman ini.'
                : 'Ask about RPM, fuel, mileage, DTCs, PIDs or maintenance. The vehicle-chat model explains supplied evidence and references. Chat history is reset when you leave this page.',
          ),
          for (final message in _history)
            Card(
              child: ListTile(
                title: LocalizedText(
                  message.role == 'user' ? 'You' : 'CarCare',
                ),
                subtitle: message.role == 'user'
                    ? Text(message.text)
                    : LocalizedText(message.text),
              ),
            ),
          TextField(
            controller: _input,
            maxLength: 512,
            minLines: 1,
            maxLines: 3,
            enabled: !_busy && vehicle != null,
            decoration: InputDecoration(
              labelText: CarCareLocale.text('Ask about this vehicle'),
              hintText: CarCareLocale.text(
                'What do my recorded fault codes mean?',
              ),
            ),
            onSubmitted: (_) => _send(),
          ),
          Row(
            children: [
              FilledButton.icon(
                onPressed: _busy || vehicle == null ? null : _send,
                icon: const Icon(Icons.send_outlined),
                label: const LocalizedText('Send'),
              ),
            ],
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
