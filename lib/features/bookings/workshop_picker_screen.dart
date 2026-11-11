import 'package:flutter/material.dart';

import '../../core/widgets/common.dart';
import 'bookings.dart';

class WorkshopPickerScreen extends StatefulWidget {
  const WorkshopPickerScreen({
    super.key,
    required this.portal,
    required this.ownerId,
    this.latitude,
    this.longitude,
  });

  final PortalBookingRepository portal;
  final int ownerId;
  final double? latitude;
  final double? longitude;

  @override
  State<WorkshopPickerScreen> createState() => _WorkshopPickerScreenState();
}

class _WorkshopPickerScreenState extends State<WorkshopPickerScreen> {
  late Future<List<Workshop>> _future = _load();
  String _query = '';

  Future<List<Workshop>> _load() => widget.portal.workshops(
    widget.ownerId,
    latitude: widget.latitude,
    longitude: widget.longitude,
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Choose a registered workshop')),
    body: ContentList(
      children: [
        TextField(
          decoration: const InputDecoration(
            labelText: 'Search workshops',
            prefixIcon: Icon(Icons.search),
            border: OutlineInputBorder(),
          ),
          onChanged: (value) =>
              setState(() => _query = value.trim().toLowerCase()),
        ),
        const SizedBox(height: 16),
        FutureBuilder<List<Workshop>>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return MessageCard(
                'Could not load registered workshops. Check your connection and try again.',
                action: TextButton(
                  onPressed: () => setState(() => _future = _load()),
                  child: const Text('Retry'),
                ),
              );
            }
            final workshops = (snapshot.data ?? [])
                .where(
                  (item) =>
                      _query.isEmpty ||
                      '${item.name} ${item.address}'.toLowerCase().contains(
                        _query,
                      ),
                )
                .toList();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (workshops.isEmpty)
                  const MessageCard(
                    'No registered workshops match your search.',
                  ),
                for (final workshop in workshops)
                  Card(
                    child: ListTile(
                      title: Text(workshop.name),
                      subtitle: Text(
                        [
                          workshop.address,
                          if (workshop.distanceKm case final distance?)
                            '${distance.toStringAsFixed(1)} km away',
                        ].join('\n'),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      isThreeLine: workshop.distanceKm != null,
                      onTap: () => Navigator.of(context).pop(workshop),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    ),
  );
}

class WorkshopSlotPickerScreen extends StatefulWidget {
  const WorkshopSlotPickerScreen({
    super.key,
    required this.portal,
    required this.ownerId,
    required this.workshop,
  });

  final PortalBookingRepository portal;
  final int ownerId;
  final Workshop workshop;

  @override
  State<WorkshopSlotPickerScreen> createState() =>
      _WorkshopSlotPickerScreenState();
}

class _WorkshopSlotPickerScreenState extends State<WorkshopSlotPickerScreen> {
  late Future<List<WorkshopSlot>> _future = _load();

  Future<List<WorkshopSlot>> _load() => widget.portal.availableSlots(
    widget.ownerId,
    widget.workshop.id,
    from: DateTime.now(),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Choose an available time')),
    body: ContentList(
      children: [
        SectionTitle(widget.workshop.name),
        const Text(
          'Times shown are local. Availability is checked again when you submit.',
        ),
        FutureBuilder<List<WorkshopSlot>>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return MessageCard(
                'Could not load available times. Check your connection and try again.',
                action: TextButton(
                  onPressed: () => setState(() => _future = _load()),
                  child: const Text('Retry'),
                ),
              );
            }
            final slots = (snapshot.data ?? [])
                .where(
                  (slot) =>
                      slot.available > 0 &&
                      slot.startsAt.isAfter(DateTime.now()),
                )
                .toList();
            return Column(
              children: [
                if (slots.isEmpty)
                  const MessageCard(
                    'No available times are currently offered. Try another workshop or refresh later.',
                  ),
                for (final slot in slots)
                  Card(
                    child: ListTile(
                      title: Text(dateText(slot.startsAt.toLocal())),
                      subtitle: Text(
                        'Until ${dateText(slot.endsAt.toLocal())} · ${slot.available} available',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(context).pop(slot),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    ),
  );
}
