import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import '../bookings/booking_screens.dart';
import '../vehicles/vehicle_screens.dart';
import 'maintenance.dart';

class MaintenanceView extends StatelessWidget {
  const MaintenanceView({super.key, required this.app});
  final AppController app;
  @override
  Widget build(BuildContext context) {
    final vehicle = app.selectedVehicle;
    if (vehicle == null) {
      return const ContentList(
        children: [
          MessageCard(
            'Add and select a vehicle to configure service intervals.',
          ),
        ],
      );
    }
    return ContentList(
      children: [
        const SectionTitle('Service Intervals'),
        Text(
          '${vehicle.plate} · ${vehicle.estimatedOdometerKm.toStringAsFixed(1)} km '
          '(${vehicle.mileageEstimated ? 'estimated from speed' : 'manual odometer'})',
        ),
        OutlinedButton.icon(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) =>
                  OdometerCorrectionScreen(app: app, vehicle: vehicle),
            ),
          ),
          icon: const Icon(Icons.edit),
          label: const Text('Correct odometer'),
        ),
        if (app.intervals.isEmpty)
          const MessageCard(
            'No intervals configured. Add engine oil, ATF oil, power steering fluid or inspections using your manufacturer’s recommended schedule.',
          ),
        for (final interval in app.intervals)
          _IntervalCard(app: app, interval: interval),
        AsyncAction(
          label: 'Configure maintenance item',
          icon: Icons.tune,
          action: () async {
            await Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => IntervalFormScreen(app: app),
              ),
            );
          },
        ),
        AsyncAction(
          label: 'Create service appointment',
          icon: Icons.add,
          action: () async {
            await Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => BookingFormScreen(app: app),
              ),
            );
          },
        ),
        OutlinedButton(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => BookingListScreen(app: app),
            ),
          ),
          child: const Text('View service appointments'),
        ),
        OutlinedButton(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => ServiceHistoryScreen(app: app),
            ),
          ),
          child: const Text('Service history'),
        ),
        const SizedBox(height: 80),
      ],
    );
  }
}

class _IntervalCard extends StatelessWidget {
  const _IntervalCard({required this.app, required this.interval});
  final AppController app;
  final MaintenanceInterval interval;
  @override
  Widget build(BuildContext context) {
    final vehicle = app.selectedVehicle!;
    final status = interval.status(vehicle.mileage);
    final color = status.due
        ? Colors.red.shade700
        : Theme.of(context).colorScheme.primary;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Text(interval.name, style: Theme.of(context).textTheme.titleLarge),
            if (interval.remarks.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Remarks: ${interval.remarks}',
                  textAlign: TextAlign.center,
                ),
              ),
            const SizedBox(height: 20),
            Semantics(
              label:
                  '${interval.name}, ${status.label}, ${status.remainingKm} kilometres and ${status.remainingDays} days remaining',
              child: SizedBox(
                width: 210,
                height: 210,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox.expand(
                      child: CircularProgressIndicator(
                        value: status.progress,
                        strokeWidth: 18,
                        color: color,
                        backgroundColor: color.withValues(alpha: .16),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (interval.kmInterval > 0)
                            Text(
                              '${status.remainingKm} km',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          if (interval.daysInterval > 0)
                            Text('${status.remainingDays} days'),
                          Text(
                            status.due
                                ? 'remaining · Service due'
                                : 'remaining · ${status.label}',
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            Text(
              'Last service: ${interval.baselineMileage} km · ${dateText(interval.baselineDate).split(' ').first}',
            ),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.center,
              children: [
                TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          IntervalFormScreen(app: app, interval: interval),
                    ),
                  ),
                  child: const Text('Configure'),
                ),
                AsyncAction(
                  label: 'Reset after service',
                  icon: Icons.restart_alt,
                  action: () async {
                    if (!await confirmAction(
                      context,
                      'Record completed service?',
                      'Reset ${interval.name} at ${vehicle.mileage} km today? A manual service record will be saved.',
                    )) {
                      return;
                    }
                    await app.maintenance.reset(
                      app.ownerId,
                      interval,
                      mileage: vehicle.mileage,
                      notes: 'Manually recorded completed service',
                    );
                    await app.refresh();
                  },
                ),
              ],
            ),
            if (status.due || status.dueSoon)
              TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => BookingFormScreen(app: app),
                  ),
                ),
                child: const Text('Book service'),
              ),
          ],
        ),
      ),
    );
  }
}

class IntervalFormScreen extends StatefulWidget {
  const IntervalFormScreen({super.key, required this.app, this.interval});
  final AppController app;
  final MaintenanceInterval? interval;
  @override
  State<IntervalFormScreen> createState() => _IntervalFormScreenState();
}

class _IntervalFormScreenState extends State<IntervalFormScreen> {
  final form = GlobalKey<FormState>();
  late final name = TextEditingController(
    text: widget.interval?.name ?? 'Engine oil',
  );
  late final km = TextEditingController(
    text: '${widget.interval?.kmInterval ?? 0}',
  );
  late final days = TextEditingController(
    text: '${widget.interval?.daysInterval ?? 0}',
  );
  late final baseline = TextEditingController(
    text:
        '${widget.interval?.baselineMileage ?? widget.app.selectedVehicle!.mileage}',
  );
  late final remarks = TextEditingController(
    text: widget.interval?.remarks ?? '',
  );
  late DateTime date = widget.interval?.baselineDate ?? DateTime.now();
  @override
  void dispose() {
    for (final c in [name, km, days, baseline, remarks]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Configure service interval')),
    body: ContentList(
      children: [
        Form(
          key: form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const MessageCard(
                'Use the manufacturer’s recommended schedule. Zero disables that threshold; at least one mileage or time threshold must be positive.',
              ),
              FormFieldInput(name, 'Maintenance item'),
              Wrap(
                spacing: 8,
                children: [
                  for (final label in [
                    'Engine oil',
                    'ATF oil',
                    'Power steering fluid',
                    'Engine inspection',
                  ])
                    ActionChip(
                      label: Text(label),
                      onPressed: () => name.text = label,
                    ),
                ],
              ),
              const SizedBox(height: 16),
              FormFieldInput(
                km,
                'Mileage interval (km)',
                number: true,
                validator: mileageValue,
              ),
              FormFieldInput(
                days,
                'Time interval (days)',
                number: true,
                validator: mileageValue,
              ),
              FormFieldInput(
                baseline,
                'Last service odometer (km)',
                number: true,
                validator: mileageValue,
              ),
              ListTile(
                title: const Text('Last service date'),
                subtitle: Text(dateText(date).split(' ').first),
                trailing: const Icon(Icons.calendar_month),
                onTap: () async {
                  final selected = await showDatePicker(
                    context: context,
                    firstDate: DateTime(1900),
                    lastDate: DateTime.now(),
                    initialDate: date,
                  );
                  if (selected != null && mounted) {
                    setState(() => date = selected);
                  }
                },
              ),
              FormFieldInput(
                remarks,
                'Remarks (optional)',
                lines: 3,
                validator: null,
              ),
              AsyncAction(
                label: 'Save interval',
                action: () async {
                  if (!form.currentState!.validate()) return;
                  final app = widget.app;
                  final item =
                      widget.interval?.copyWith(
                        name: name.text.trim(),
                        kmInterval: int.parse(km.text),
                        daysInterval: int.parse(days.text),
                        baselineMileage: int.parse(baseline.text),
                        baselineDate: date,
                        remarks: remarks.text.trim(),
                      ) ??
                      MaintenanceInterval.create(
                        vehicleId: app.selectedVehicle!.id,
                        name: name.text.trim(),
                        kmInterval: int.parse(km.text),
                        daysInterval: int.parse(days.text),
                        baselineMileage: int.parse(baseline.text),
                        baselineDate: date,
                        remarks: remarks.text.trim(),
                      );
                  await app.maintenance.save(app.ownerId, item);
                  await app.refresh();
                  if (context.mounted) Navigator.pop(context);
                },
              ),
              if (widget.interval != null)
                TextButton(
                  onPressed: () async {
                    if (!await confirmAction(
                      context,
                      'Remove interval?',
                      'The interval will be removed. Existing completed-service records are kept.',
                    )) {
                      return;
                    }
                    try {
                      await widget.app.maintenance.delete(
                        widget.app.ownerId,
                        widget.interval!,
                      );
                      await widget.app.refresh();
                      if (context.mounted) Navigator.pop(context);
                    } catch (error) {
                      if (context.mounted) showError(context, error);
                    }
                  },
                  child: const Text('Remove interval'),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

class ServiceHistoryScreen extends StatefulWidget {
  const ServiceHistoryScreen({super.key, required this.app});
  final AppController app;
  @override
  State<ServiceHistoryScreen> createState() => _ServiceHistoryScreenState();
}

class _ServiceHistoryScreenState extends State<ServiceHistoryScreen> {
  late final history = widget.app.maintenance.history(
    widget.app.ownerId,
    widget.app.selectedVehicle!.id,
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Service history')),
    body: FutureBuilder<List<ServiceRecord>>(
      future: history,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return ContentList(children: [MessageCard('${snapshot.error}')]);
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        return ContentList(
          children: [
            if (snapshot.data!.isEmpty)
              const MessageCard('No completed services have been recorded.'),
            for (final record in snapshot.data!)
              Card(
                child: ListTile(
                  title: Text(record.name),
                  subtitle: Text(
                    [
                      '${record.mileage} km · ${dateText(record.performedAt)}',
                      if (record.notes.isNotEmpty) record.notes,
                      if (record.remarks.isNotEmpty)
                        'Remarks: ${record.remarks}',
                    ].join('\n'),
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}
