import 'package:flutter/material.dart';
import '../../l10n/locale_controller.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import '../maintenance/derived_maintenance.dart';

/// Booking requests use notes on the existing portal API. Draft metadata keeps
/// selections separate so reopening a draft never parses or duplicates prose.
String serviceRequestNotes(Map<String, String> items, String notes) => [
  if (items.isNotEmpty)
    '${CarCareLocale.text('Selected maintenance items:')}\n${items.values.map((name) => '- $name').join('\n')}',
  if (notes.trim().isNotEmpty) notes.trim(),
].join('\n\n');

class ServiceRequestChecklist extends StatelessWidget {
  const ServiceRequestChecklist({
    super.key,
    required this.app,
    required this.selected,
    required this.onChanged,
    this.enabled = true,
  });

  final AppController app;
  final Map<String, String> selected;
  final void Function(String id, String name, bool checked) onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final vehicle = app.selectedVehicle;
    final items = [
      for (final interval in app.intervals)
        if (interval.vehicleId == vehicle?.id)
          (
            interval.id,
            interval.name,
            interval.status(vehicle!.mileage).due
                ? 'Overdue'
                : interval.status(vehicle.mileage).dueSoon
                ? 'Upcoming'
                : 'On track',
          ),
      for (final item in app.derivedMaintenance)
        if (item.source == DerivedMaintenanceSource.pid)
          (item.id, item.name, 'Overdue · ${item.displayValue}'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('Maintenance items (optional)'),
        if (items.isEmpty)
          const MessageCard(
            'No maintenance items configured for this vehicle.',
          ),
        for (final (id, name, status) in items)
          CheckboxListTile(
            key: ValueKey('service-item-$id'),
            contentPadding: EdgeInsets.zero,
            title: Text(name),
            subtitle: Text(status),
            value: selected.containsKey(id),
            onChanged: enabled
                ? (value) => onChanged(id, name, value ?? false)
                : null,
          ),
      ],
    );
  }
}
