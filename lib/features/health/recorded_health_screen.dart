import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import 'health_model.dart';

class RecordedHealthScreen extends StatefulWidget {
  const RecordedHealthScreen({super.key, required this.app});
  final AppController app;
  @override
  State<RecordedHealthScreen> createState() => _RecordedHealthScreenState();
}

class _RecordedHealthScreenState extends State<RecordedHealthScreen>
    with WidgetsBindingObserver {
  HealthAssessment? _assessment;
  String? _notice;
  bool _loading = true;
  int _request = 0;
  String? _vehicleId;
  int? _ownerId;
  bool _urgent = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.app.addListener(_contextChanged);
    _rememberContext();
    unawaited(_load());
  }

  void _rememberContext() {
    _vehicleId = widget.app.selectedVehicle?.id;
    _ownerId = widget.app.ownerId;
    _urgent = widget.app.diagnostics.severeFault;
  }

  void _contextChanged() {
    if (_vehicleId != widget.app.selectedVehicle?.id ||
        _ownerId != widget.app.ownerId ||
        _urgent != widget.app.diagnostics.severeFault) {
      _request++;
      unawaited(widget.app.health.unload().catchError((Object _) {}));
      _rememberContext();
      if (mounted) {
        setState(() {
          _assessment = null;
          _loading = false;
          _notice = 'Vehicle information changed. Refresh the stored records before continuing.';
        });
      }
    }
  }

  Future<void> _load({bool replay = false}) async {
    final vehicle = widget.app.selectedVehicle;
    final owner = widget.app.ownerId;
    if (vehicle == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _notice = 'Select a vehicle to view its recorded information.';
        });
      }
      return;
    }
    final request = ++_request;
    setState(() {
      _loading = true;
      _notice = null;
    });
    try {
      await widget.app.health.cancel();
      if (!mounted || request != _request) return;
      final result = replay
          ? await widget.app.health.explainRecordedRpm(
              owner,
              vehicle.id,
              mileage: vehicle.mileage,
              urgentWarning: widget.app.diagnostics.severeFault,
            )
          : await widget.app.health.evaluate(
              owner,
              vehicle.id,
              mileage: vehicle.mileage,
              urgentWarning: widget.app.diagnostics.severeFault,
            );
      if (!mounted ||
          request != _request ||
          widget.app.ownerId != owner ||
          widget.app.selectedVehicle?.id != vehicle.id) {
        return;
      }
      setState(() {
        _assessment = result;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || request != _request) return;
      setState(() {
        _loading = false;
        _notice = 'The explanation is unavailable right now. Your stored records remain on this device. Please retry.';
      });
    }
  }

  Future<void> _stop({bool unload = false}) async {
    _request++;
    if (mounted) {
      setState(() {
        _loading = false;
        _notice = 'Explanation stopped. Refresh the records or try the recorded RPM explanation again.';
      });
    }
    if (unload) {
      await widget.app.health.unload();
    } else {
      await widget.app.health.cancel();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      unawaited(_stop(unload: true).catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    _request++;
    WidgetsBinding.instance.removeObserver(this);
    widget.app.removeListener(_contextChanged);
    unawaited(widget.app.health.unload().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final assessment = _assessment;
    final vehicle = widget.app.selectedVehicle;
    return Scaffold(
      appBar: AppBar(title: const LocalizedText('Recorded Vehicle Information')),
      body: ContentList(
        children: [
          const Icon(Icons.history_outlined, size: 56),
          const MessageCard(
            'Stored readings describe when they were recorded. They cannot establish the vehicle’s current health or permission to drive.',
          ),
          if (_loading) ...[
            const Center(child: CircularProgressIndicator()),
            const LocalizedText('Preparing your offline explanation…'),
            TextButton.icon(
              onPressed: () => _stop(),
              icon: const Icon(Icons.stop_circle_outlined),
              label: const LocalizedText('Cancel'),
            ),
          ],
          if (_notice != null) MessageCard(_notice!),
          if (assessment != null) ...[
            SectionTitle(
              assessment.isRecordedReplay
                  ? 'Recorded RPM explanation'
                  : 'Recorded facts and limitations',
            ),
            if (assessment.isRecordedReplay)
              const MessageCard(
                'This explains one stored engine-speed reading as a hypothetical snapshot. Its original timestamp is shown below. It does not describe the vehicle now; other recorded facts remain separate.',
              ),
            MessageCard(assessment.message),
            if (assessment.severity == 'urgent' && assessment.action != null)
              MessageCard(assessment.action!),
            if (assessment.usedOfflineExplanation)
              const LocalizedText('Generated offline · limited to this recorded RPM'),
            Text(
              '${assessment.sampleCount} successful telemetry samples stored locally.',
            ),
            if (assessment.recordedAt != null)
              Text(
                'Engine-speed record: ${assessment.recordedAt!.toLocal().toIso8601String()} (local time).',
              ),
            if (vehicle != null)
              Text(
                'Vehicle odometer record: ${vehicle.estimatedOdometerKm.toStringAsFixed(1)} km (${vehicle.mileageEstimated ? 'estimated' : 'manual'}). Its recording date is not available here.',
              ),
            for (final finding in assessment.findings) MessageCard(finding),
            if (assessment.state == HealthState.modelNotConfigured)
              const MessageCard(
                'Offline explanations are not enabled in this setup. Your stored facts remain available.',
              ),
            if (assessment.recordedRpmAvailable)
              FilledButton.icon(
                onPressed: _loading ? null : () => _load(replay: true),
                icon: const Icon(Icons.auto_awesome_outlined),
                label: Text(
                  assessment.state == HealthState.unavailable
                      ? 'Retry recorded RPM explanation'
                      : 'Explain recorded RPM',
                ),
              ),
          ],
          OutlinedButton.icon(
            onPressed: _loading || vehicle == null ? null : () => _load(),
            icon: const Icon(Icons.refresh),
            label: const LocalizedText('Refresh stored records'),
          ),
          const MessageCard(
            'A recorded RPM explanation has limited scope. Known faults and critical warnings use fixed guidance instead. Ask a qualified mechanic to assess a suspected fault.',
          ),
        ],
      ),
    );
  }
}
