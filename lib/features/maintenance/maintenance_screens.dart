import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../l10n/diagnostic_localization.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import '../bookings/booking_screens.dart';
import '../bookings/bookings.dart';
import '../vehicles/vehicle_screens.dart';
import '../vehicles/vehicles.dart';
import '../diagnostics/dtc_presentation.dart';
import 'derived_maintenance.dart';
import 'maintenance.dart';

String _lastServiceDateText(BuildContext context, DateTime date) => DateFormat(
  'dd - MMM - yyyy',
  Localizations.localeOf(context).toString(),
).format(date.toLocal());

class MaintenanceView extends StatelessWidget {
  const MaintenanceView({super.key, required this.app});
  final AppController app;
  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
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
          label: const LocalizedText('Correct odometer'),
        ),
        if (app.intervals.isEmpty)
          const MessageCard(
            'No intervals configured. Add engine oil, ATF oil, power steering fluid or inspections using your manufacturer’s recommended schedule.',
          ),
        for (final interval in app.intervals)
          _IntervalCard(
            key: ValueKey(interval.id),
            app: app,
            interval: interval,
          ),
        for (final item in app.derivedMaintenance)
          _DerivedCard(key: ValueKey(item.id), app: app, item: item),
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
          child: const LocalizedText('View service appointments'),
        ),
        OutlinedButton(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => ServiceHistoryScreen(app: app),
            ),
          ),
          child: const LocalizedText('Service history'),
        ),
        const SizedBox(height: 80),
      ],
    );
  }
}

class _IntervalCard extends StatelessWidget {
  const _IntervalCard({super.key, required this.app, required this.interval});
  final AppController app;
  final MaintenanceInterval interval;
  @override
  Widget build(BuildContext context) {
    final vehicle = app.selectedVehicle!;
    final status = interval.status(vehicle.mileage);
    return _MaintenanceItemCard(
      name: interval.name,
      remarks: interval.remarks,
      due: status.due,
      progress: status.progress,
      semantics:
          '${interval.name}, ${status.label}, ${status.remainingKm} kilometres and ${status.remainingDays} days remaining',
      indicator: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (interval.kmInterval > 0)
            Text(
              '${status.remainingKm} km',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          if (interval.daysInterval > 0) Text('${status.remainingDays} days'),
          Text(
            status.due
                ? 'remaining · Service due'
                : 'remaining · ${status.label}',
            textAlign: TextAlign.center,
          ),
        ],
      ),
      footer:
          'Last service: ${interval.baselineMileage} km · '
          '${_lastServiceDateText(context, interval.baselineDate)}',
      actions: [
        TextButton(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => IntervalFormScreen(app: app, interval: interval),
            ),
          ),
          child: const LocalizedText('Configure'),
        ),
        AsyncAction(
          label: 'Reset After Service',
          icon: Icons.restart_alt,
          action: () => _resetInterval(context, app, interval),
        ),
      ],
    );
  }
}

/// The same layout is used for scheduled, PID and DTC maintenance items.
class _MaintenanceItemCard extends StatelessWidget {
  const _MaintenanceItemCard({
    required this.name,
    required this.remarks,
    required this.due,
    required this.progress,
    required this.semantics,
    required this.indicator,
    required this.footer,
    required this.actions,
    this.indicatorColor,
  });
  final String name, remarks, semantics, footer;
  final bool due;
  final double progress;
  final Widget indicator;
  final List<Widget> actions;
  final Color? indicatorColor;

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final color =
        indicatorColor ??
        (due ? Colors.red.shade700 : Theme.of(context).colorScheme.primary);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Text(name, style: Theme.of(context).textTheme.titleLarge),
            if (remarks.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(remarks, textAlign: TextAlign.center),
              ),
            const SizedBox(height: 20),
            Semantics(
              label: semantics,
              child: SizedBox(
                width: 210,
                height: 210,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox.expand(
                      child: CircularProgressIndicator(
                        value: progress,
                        strokeWidth: 18,
                        color: color,
                        backgroundColor: color.withValues(alpha: .16),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(28),
                      child: indicator,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            Text(footer, textAlign: TextAlign.center),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.center,
              children: actions,
            ),
          ],
        ),
      ),
    );
  }
}

void _checkWorkspace(AppController app, int owner, String vehicleId) {
  if (app.ownerId != owner || app.selectedVehicle?.id != vehicleId) {
    throw StateError(
      'The selected account or vehicle changed. Reopen Service Intervals.',
    );
  }
}

Future<void> _refreshMaintenance(
  BuildContext context,
  AppController app,
  int owner,
  String vehicleId,
) async {
  _checkWorkspace(app, owner, vehicleId);
  await app.refresh();
  try {
    await app.syncCloud();
  } catch (_) {
    // Upload intents are durable. Do not repeat an ECU clear or record another
    // service merely because the network is unavailable after a local commit.
  }
  _checkWorkspace(app, owner, vehicleId);
  await app.refresh();
  if (context.mounted) {
    final sync = app.cloudSync;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          sync != null && (sync.pendingCount > 0 || sync.error != null)
              ? 'Service saved on this device. Supabase sync is pending.'
              : 'Service record saved and maintenance refreshed.',
        ),
      ),
    );
  }
}

Future<void> _resetInterval(
  BuildContext context,
  AppController app,
  MaintenanceInterval interval,
) async {
  final owner = app.ownerId;
  final vehicleId = interval.vehicleId;
  _checkWorkspace(app, owner, vehicleId);
  final update = await showDialog<bool>(
    context: context,
    builder: (dialog) => SimpleDialog(
      title: const LocalizedText('Reset After Service'),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
          child: Text(
            'Reuse or update the service interval for ${interval.name}? '
            'Both options record the current odometer and today’s date.',
          ),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(dialog, false),
          child: const LocalizedText('Reuse existing interval'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(dialog, true),
          child: const LocalizedText('Update interval'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(dialog),
          child: const LocalizedText('Cancel'),
        ),
      ],
    ),
  );
  if (update == null || !context.mounted) return;
  _checkWorkspace(app, owner, vehicleId);
  if (update) {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => IntervalFormScreen(
          app: app,
          interval: interval,
          resetAfterService: true,
        ),
      ),
    );
    return;
  }
  final mileage = app.selectedVehicle!.mileage;
  if (!await confirmAction(
    context,
    'Confirm service reset?',
    'Reset ${interval.name} at $mileage km today, keeping the existing '
        '${interval.kmInterval} km / ${interval.daysInterval} day thresholds? '
        'A completed-service record will be saved.',
  )) {
    return;
  }
  _checkWorkspace(app, owner, vehicleId);
  await app.maintenance.reset(
    owner,
    interval,
    mileage: app.selectedVehicle!.mileage,
    notes: 'Manually recorded completed service; existing service interval reused.',
  );
  if (context.mounted) {
    await _refreshMaintenance(context, app, owner, vehicleId);
  }
}

class _DerivedCard extends StatelessWidget {
  const _DerivedCard({super.key, required this.app, required this.item});
  final AppController app;
  final DerivedMaintenanceItem item;

  Future<void> _reset(BuildContext context) async {
    final owner = app.ownerId;
    final vehicle = app.selectedVehicle!;
    _checkWorkspace(app, owner, vehicle.id);
    final dtc = item.source == DerivedMaintenanceSource.dtc;
    final scanner = app.diagnostics.controller;
    if (dtc && app.diagnostics.backgroundStorageInUse) {
      throw StateError(
        'Stop background monitoring and connect the scanner in CarCare before clearing DTCs.',
      );
    }
    if (dtc && !scanner.ready) {
      throw StateError(
        'Connect the scanner to this vehicle before resetting a DTC item.',
      );
    }
    final supported = dtc && scanner.canClearDtcs;
    final warning = dtc
        ? supported
              ? 'The available ECU method clears ALL supported DTCs, not just ${item.code}. '
                    'It may also erase freeze-frame data and reset readiness monitors. '
                    'Stop the vehicle, switch the engine off and leave ignition on. '
                    'The ECU will be rescanned before resolving ${item.code} in CarCare. '
                    'Clearing codes is not proof of repair.'
              : 'This ECU profile has no supported clearing method. ${item.code} will '
                    'be marked resolved in CarCare only; ECU codes will remain unchanged. '
                    'This is not proof of repair.'
        : 'Record completed service for ${item.name} at ${vehicle.mileage} km today? '
              'The ECU service counter is not reprogrammed. A new due reading can show this item again.';
    if (!await confirmAction(
      context,
      dtc ? 'Confirm DTC reset?' : 'Confirm service reset?',
      warning,
    )) {
      return;
    }
    _checkWorkspace(app, owner, vehicle.id);
    if (supported) {
      final remaining = await app.diagnostics.clearDtcs(owner, vehicle.id);
      _checkWorkspace(app, owner, vehicle.id);
      if (remaining.contains(item.code)) {
        await app.refresh();
        throw StateError(
          '${item.code} is still reported by the ECU. It has not been marked resolved. Arrange further diagnosis.',
        );
      }
    }
    _checkWorkspace(app, owner, vehicle.id);
    final record = ServiceRecord(
      id: newRecordId(),
      vehicleId: vehicle.id,
      intervalId: item.id,
      name: item.name.length > 160 ? item.name.substring(0, 160) : item.name,
      mileage: app.selectedVehicle!.mileage,
      performedAt: DateTime.now(),
      notes: dtc
          ? 'Manually recorded service for ${item.code}. '
                '${supported ? 'ECU all-code clear acknowledged; rescan did not report this code.' : 'System resolution only; ECU clearing unavailable.'} '
                'DTC clearance is not proof of repair.'
          : 'Manually recorded service following an ECU service indicator. ECU counter unchanged.',
      remarks: item.detail,
    );
    await app.maintenance.recordDerivedService(
      owner,
      record,
      dtcCode: item.code,
      faultTimestamp: dtc ? item.recordedAt : null,
      ecuCleared: supported,
    );
    if (context.mounted) {
      await _refreshMaintenance(context, app, owner, vehicle.id);
    }
  }

  @override
  Widget build(BuildContext context) => _MaintenanceItemCard(
    name: item.localizedName,
    indicatorColor: item.source == DerivedMaintenanceSource.dtc
        ? dtcSeverityColor(item.detail, critical: item.severe)
        : null,
    remarks: item.source == DerivedMaintenanceSource.dtc
        ? localizedDiagnostic(dtcSummaryText(item.detail), code:item.code)
        : item.detail,
    due: true,
    progress: 1,
    semantics:
        '${item.name}, ${item.displayValue}, recorded maintenance indicator',
    indicator: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          item.displayValue,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        Text(
          item.source == DerivedMaintenanceSource.dtc
              ? 'DTC inspection'
              : 'ECU service due',
          textAlign: TextAlign.center,
        ),
      ],
    ),
    footer: [
      'Recorded: ${dateText(item.recordedAt)}',
      if (item.lastService case final service?)
        'Last service: ${service.mileage} km · '
            '${_lastServiceDateText(context, service.performedAt)}'
      else
        'No completed service recorded',
    ].join('\n'),
    actions: [
      AsyncAction(
        label: 'Reset After Service',
        icon: Icons.restart_alt,
        action: () => _reset(context),
      ),
    ],
  );
}

class IntervalFormScreen extends StatefulWidget {
  const IntervalFormScreen({
    super.key,
    required this.app,
    this.interval,
    this.resetAfterService = false,
  }) : assert(!resetAfterService || interval != null);
  final AppController app;
  final MaintenanceInterval? interval;
  final bool resetAfterService;
  @override
  State<IntervalFormScreen> createState() => _IntervalFormScreenState();
}

class _IntervalFormScreenState extends State<IntervalFormScreen> {
  late final int _owner;
  late final String _vehicleId;
  @override
  void initState() {
    super.initState();
    _owner = widget.app.ownerId;
    _vehicleId = widget.interval?.vehicleId ?? widget.app.selectedVehicle!.id;
  }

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
  String? _thresholdValue(String? text, TextEditingController other) {
    final value = int.tryParse(text?.trim() ?? '');
    if (!RegExp(r'^\d+$').hasMatch(text?.trim() ?? '') ||
        value == null ||
        value < 0 ||
        value > 2147483647) {
      return 'Enter a whole number from 0 to 2147483647.';
    }
    if (value == 0 && int.tryParse(other.text.trim()) == 0) {
      return 'At least one service interval must be greater than zero.';
    }
    if (value + (int.tryParse(other.text.trim()) ?? 0) > 2147483647) {
      return 'The combined interval values are too large.';
    }
    return null;
  }

  @override
  void dispose() {
    for (final c in [name, km, days, baseline, remarks]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        widget.resetAfterService
            ? 'Update interval and reset'
            : 'Configure service interval',
      ),
    ),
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
              if (widget.resetAfterService)
                MessageCard(
                  '${widget.interval!.name}: the last serviced mileage '
                  'will use the current odometer and the last serviced date will be today.',
                ),
              if (!widget.resetAfterService) ...[
                FormFieldInput(
                  name,
                  'Maintenance item',
                  validator: (v) =>
                      v == null || v.trim().isEmpty || v.trim().length > 160
                      ? 'Enter a name using 1 to 160 characters.'
                      : null,
                ),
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
                        label: LocalizedText(label),
                        onPressed: () => name.text = label,
                      ),
                  ],
                ),
                const SizedBox(height: 16),
              ],
              FormFieldInput(
                km,
                'Mileage Interval (km)',
                number: true,
                validator: (v) => _thresholdValue(v, days),
              ),
              FormFieldInput(
                days,
                'Time Interval (days)',
                number: true,
                validator: (v) => _thresholdValue(v, km),
              ),
              if (!widget.resetAfterService) ...[
                FormFieldInput(
                  baseline,
                  'Last service odometer (km)',
                  number: true,
                  validator: mileageValue,
                ),
                ListTile(
                  title: const LocalizedText('Last service date'),
                  subtitle: Text(_lastServiceDateText(context, date)),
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
                  validator: (v) => (v?.length ?? 0) > 4000
                      ? 'Use at most 4000 characters.'
                      : null,
                ),
              ],
              AsyncAction(
                label: widget.resetAfterService
                    ? 'Reset After Service'
                    : 'Save interval',
                action: () async {
                  if (!form.currentState!.validate()) return;
                  final app = widget.app;
                  _checkWorkspace(app, _owner, _vehicleId);
                  if (widget.resetAfterService) {
                    final mileage = app.selectedVehicle!.mileage;
                    if (!await confirmAction(
                      context,
                      'Confirm service reset?',
                      'Save ${km.text.trim()} km / ${days.text.trim()} day thresholds '
                          'and reset ${widget.interval!.name} at $mileage km today? '
                          'A completed-service record will be saved.',
                    )) {
                      return;
                    }
                    _checkWorkspace(app, _owner, _vehicleId);
                    await app.maintenance.reset(
                      _owner,
                      widget.interval!,
                      mileage: app.selectedVehicle!.mileage,
                      kmInterval: int.parse(km.text.trim()),
                      daysInterval: int.parse(days.text.trim()),
                      notes: 'Manually recorded completed service; service interval updated.',
                    );
                    if (context.mounted) {
                      await _refreshMaintenance(
                        context,
                        app,
                        _owner,
                        _vehicleId,
                      );
                    }
                    if (context.mounted) Navigator.pop(context);
                    return;
                  }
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
              if (widget.interval != null && !widget.resetAfterService)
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
                  child: const LocalizedText('Remove interval'),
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
  late Future<List<ServiceRecord>> history;
  List<MaintenanceInterval>? _intervalSnapshot;
  int? _owner;
  String? _vehicleId;

  @override
  void initState() {
    super.initState();
    _reload();
    widget.app.addListener(_changed);
  }

  void _reload() {
    _intervalSnapshot = widget.app.intervals;
    _owner = widget.app.ownerId;
    _vehicleId = widget.app.selectedVehicle?.id;
    history = _vehicleId == null
        ? Future.value([])
        : _loadHistory(_owner!, _vehicleId!);
  }

  String? _historyMessage;
  Future<List<ServiceRecord>> _loadHistory(int owner, String vehicleId) async {
    final records = await widget.app.maintenance.history(owner, vehicleId);
    final repository = widget.app.bookings;
    _historyMessage = null;
    if (repository is PortalBookingRepository) {
      try {
        await (repository as PortalBookingRepository).refreshBookings(owner);
      } catch (_) {
        _historyMessage = 'Workshop history could not be refreshed. Showing saved completed services.';
      }
    }
    final appointments = await repository.list(owner, vehicleId: vehicleId);
    if (widget.app.ownerId != owner ||
        widget.app.selectedVehicle?.id != vehicleId) {
      return [];
    }
    final merged = {for (final record in records) record.id: record};
    for (final booking in appointments) {
      if (booking.status != BookingStatus.completed ||
          booking.remoteId == null ||
          booking.submissionPending) {
        continue;
      }
      final id = 'appointment:${booking.appointmentId ?? booking.remoteId}';
      final tasks = (booking.serviceChecklist?['tasks'] as List? ?? [])
          .whereType<Map>();
      merged.putIfAbsent(
        id,
        () => ServiceRecord(
          id: id,
          vehicleId: vehicleId,
          intervalId: id,
          name: booking.workshopName,
          mileage: (booking.vehicleSnapshot['mileage'] as num?)?.toInt() ?? 0,
          performedAt: booking.scheduledAt,
          notes: {
            booking.serviceType,
            if (booking.notes.isNotEmpty) booking.notes,
            for (final task in tasks)
              '${task['description']} (${task['status']})',
            if (booking.assignedMechanic != null)
              'Mechanic: ${booking.assignedMechanic}',
          }.join('\n'),
        ),
      );
    }
    return merged.values.toList()
      ..sort((a, b) => b.performedAt.compareTo(a.performedAt));
  }

  void _changed() {
    if (!mounted) return;
    if (!identical(_intervalSnapshot, widget.app.intervals) ||
        _owner != widget.app.ownerId ||
        _vehicleId != widget.app.selectedVehicle?.id) {
      setState(_reload);
    }
  }

  @override
  void dispose() {
    widget.app.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const LocalizedText('Service history')),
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
            TextButton.icon(
              onPressed: () => setState(_reload),
              icon: const Icon(Icons.refresh),
              label: const LocalizedText('Refresh history'),
            ),
            if (_historyMessage != null) MessageCard(_historyMessage!),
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
