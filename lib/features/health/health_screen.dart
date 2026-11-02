import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import 'health_model.dart';

class HealthScreen extends StatefulWidget {
  const HealthScreen({super.key, required this.app});
  final AppController app;
  @override
  State<HealthScreen> createState() => _HealthScreenState();
}

class _HealthScreenState extends State<HealthScreen> {
  late Future<HealthAssessment> result = _load();
  Future<HealthAssessment> _load() => widget.app.health.evaluate(
    widget.app.ownerId,
    widget.app.selectedVehicle!.id,
    mileage: widget.app.selectedVehicle!.mileage,
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Vehicle Health')),
    body: FutureBuilder<HealthAssessment>(
      future: result,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return ContentList(
            children: [
              MessageCard('${snapshot.error}'),
              AsyncAction(
                label: 'Retry',
                action: () async {
                  setState(() => result = _load());
                },
              ),
            ],
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final assessment = snapshot.data!;
        return ContentList(
          children: [
            const Icon(Icons.health_and_safety_outlined, size: 64),
            SectionTitle(switch (assessment.state) {
              HealthState.modelNotConfigured => 'AI model not configured',
              HealthState.noTelemetry => 'No telemetry available',
              HealthState.unavailable => 'Health assessment unavailable',
              HealthState.ready => 'Vehicle health assessment',
            }),
            MessageCard(assessment.message),
            Text(
              '${assessment.sampleCount} successful telemetry samples available locally.',
            ),
            Text('Manual odometer: ${widget.app.selectedVehicle!.mileage} km'),
            if (assessment.state == HealthState.modelNotConfigured)
              const MessageCard(
                'Task 4 must supply a validated model, preprocessing and inference implementation. No data has been sent to an AI service and no AI health score has been generated.',
              ),
            for (final finding in assessment.findings) MessageCard(finding),
            AsyncAction(
              label: 'Refresh telemetry data',
              icon: Icons.refresh,
              action: () async {
                setState(() => result = _load());
              },
            ),
          ],
        );
      },
    ),
  );
}
