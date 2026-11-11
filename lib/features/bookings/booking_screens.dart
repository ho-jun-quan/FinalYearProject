import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import '../vehicles/vehicles.dart';
import 'bookings.dart';
import 'portal_booking_form.dart';

String _transportLabel(TransportMethod method) => switch (method) {
  TransportMethod.flatbed => 'Flatbed truck',
  TransportMethod.wheelLift => 'Wheel-lift truck',
  TransportMethod.strap => 'Tow strap',
  TransportMethod.ownPower => 'Own power',
};

const _localBookingNotice =
    'Stored on this device only. The Online Workshop Portal is not connected; '
    'no workshop has received this booking and emergency dispatch is unavailable.';

class BookingListScreen extends StatefulWidget {
  const BookingListScreen({
    super.key,
    required this.app,
    this.emergency = false,
  });
  final AppController app;
  final bool emergency;
  @override
  State<BookingListScreen> createState() => _BookingListScreenState();
}

class _BookingListScreenState extends State<BookingListScreen> {
  late Future<List<Booking>> _future;
  String? _syncError;
  @override
  void initState() {
    super.initState();
    _future = _read();
  }

  Future<List<Booking>> _read() async {
    final vehicle = widget.app.selectedVehicle;
    if (vehicle == null && widget.app.bookings is! PortalBookingRepository) {
      return [];
    }
    final repo = widget.app.bookings;
    if (repo is PortalBookingRepository) {
      try {
        await (repo as PortalBookingRepository).refreshBookings(
          widget.app.ownerId,
        );
        _syncError = null;
      } catch (e) {
        _syncError =
            'Unable to refresh workshop status. Showing saved records. $e';
      }
    }
    return (await widget.app.bookings.list(
      widget.app.ownerId,
      vehicleId: repo is PortalBookingRepository ? null : vehicle?.id,
    )).where((booking) => booking.emergency == widget.emergency).toList();
  }

  Future<void> _reload() async {
    if (!mounted) return;
    setState(() => _future = _read());
    await _future;
  }

  Future<void> _create() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            BookingFormScreen(app: widget.app, emergency: widget.emergency),
      ),
    );
    await _reload();
  }

  Widget _bookingTile(Booking booking) => Card(
    child: ListTile(
      leading: Icon(
        booking.emergency ? Icons.sos : Icons.calendar_month_outlined,
      ),
      title: Text(booking.workshopName),
      subtitle: Text(
        '${booking.serviceType}\n${dateText(booking.scheduledAt)}\n${booking.statusLabel}',
      ),
      isThreeLine: true,
      trailing: const Icon(Icons.chevron_right),
      onTap: () async {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                BookingDetailScreen(app: widget.app, booking: booking),
          ),
        );
        await _reload();
      },
    ),
  );
  @override
  Widget build(BuildContext context) {
    final vehicle = widget.app.selectedVehicle;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.emergency ? 'Emergency requests' : 'Appointments'),
        actions: [
          IconButton(
            tooltip: widget.emergency
                ? 'View routine appointments'
                : 'View emergency drafts',
            icon: Icon(
              widget.emergency
                  ? Icons.calendar_month_outlined
                  : Icons.emergency_outlined,
            ),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => BookingListScreen(
                  app: widget.app,
                  emergency: !widget.emergency,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: () => _reload(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: vehicle == null
          ? null
          : FloatingActionButton.extended(
              onPressed: _create,
              icon: Icon(widget.emergency ? Icons.sos : Icons.add),
              label: Text(
                widget.emergency ? 'Emergency draft' : 'Book service',
              ),
            ),
      body: vehicle == null && widget.app.bookings is! PortalBookingRepository
          ? const ContentList(
              children: [
                MessageCard(
                  'Add and select a vehicle in Settings before creating a request.',
                ),
              ],
            )
          : FutureBuilder<List<Booking>>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return ContentList(
                    children: [
                      MessageCard(
                        'Could not load bookings: ${snapshot.error}',
                        action: TextButton(
                          onPressed: () => _reload(),
                          child: const Text('Retry'),
                        ),
                      ),
                    ],
                  );
                }
                final items = snapshot.data ?? [];
                final now = DateTime.now();
                final upcoming =
                    items
                        .where(
                          (item) =>
                              !item.isHistory &&
                              !item.scheduledAt.isBefore(now),
                        )
                        .toList()
                      ..sort((a, b) => a.scheduledAt.compareTo(b.scheduledAt));
                final history = items
                    .where(
                      (item) =>
                          item.isHistory || item.scheduledAt.isBefore(now),
                    )
                    .toList();
                return RefreshIndicator(
                  onRefresh: _reload,
                  child: ContentList(
                    children: [
                      Text(
                        widget.app.bookings is PortalBookingRepository
                            ? 'Appointments for all your vehicles'
                            : vehicle!.displayName,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      MessageCard(
                        widget.app.bookings is PortalBookingRepository
                            ? 'Saved drafts stay on this device until submitted. Refresh to retrieve workshop responses.'
                            : _localBookingNotice,
                        icon: Icons.cloud_off_outlined,
                      ),
                      if (_syncError != null) MessageCard(_syncError!),
                      if (widget.emergency)
                        const MessageCard(
                          'For urgent danger, use your local emergency number or contact roadside assistance directly. '
                          'A local emergency draft does not contact a dispatcher.',
                          icon: Icons.warning_amber,
                        ),
                      const SectionTitle('Upcoming'),
                      if (upcoming.isEmpty)
                        const MessageCard('No upcoming local drafts.'),
                      ...upcoming.map(_bookingTile),
                      const SectionTitle('Past drafts & history'),
                      if (history.isEmpty)
                        const MessageCard('No past or cancelled records.'),
                      ...history.map(_bookingTile),
                      const SizedBox(height: 96),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

class BookingDetailScreen extends StatefulWidget {
  const BookingDetailScreen({
    super.key,
    required this.app,
    required this.booking,
  });
  final AppController app;
  final Booking booking;
  @override
  State<BookingDetailScreen> createState() => _BookingDetailScreenState();
}

class _BookingDetailScreenState extends State<BookingDetailScreen> {
  late Booking _booking;
  @override
  void initState() {
    super.initState();
    _booking = widget.booking;
  }

  Future<void> _reload() async {
    final records = await widget.app.bookings.list(widget.app.ownerId);
    final matches = records.where((item) => item.id == _booking.id).toList();
    if (mounted && matches.isNotEmpty) {
      setState(() => _booking = matches.single);
    }
  }

  Future<void> _edit() async {
    if (_booking.vehicleId != widget.app.selectedVehicle?.id) {
      final match = widget.app.vehicleList
          .where((v) => v.id == _booking.vehicleId)
          .firstOrNull;
      if (match == null) {
        showError(
          context,
          'Add this vehicle in Settings before changing its appointment.',
        );
        return;
      }
      await widget.app.selectVehicle(match.id);
      if (!mounted) return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BookingFormScreen(
          app: widget.app,
          booking: _booking,
          emergency: _booking.emergency,
        ),
      ),
    );
    await _reload();
  }

  Future<void> _cancel() async {
    if (!await confirmAction(
      context,
      _booking.localOnly ? 'Cancel local draft?' : 'Cancel appointment?',
      _booking.localOnly
          ? 'Cancel this draft on this device? It has not been sent to a workshop or dispatcher.'
          : 'Cancel this request and notify the workshop? Cancellation is confirmed only after the server responds.',
    )) {
      return;
    }
    await widget.app.bookings.cancel(widget.app.ownerId, _booking.id);
    await widget.app.refresh();
    await _reload();
  }

  Widget _line(String label, Object? value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Text('$label: ${value ?? 'Not recorded'}'),
  );
  @override
  Widget build(BuildContext context) {
    final item = _booking;
    final vehicle = item.vehicleSnapshot;
    final customer = item.customerSnapshot;
    final rawSamples = item.telemetrySnapshot['samples'];
    final samples = rawSamples is List
        ? rawSamples.whereType<Map>().toList()
        : <Map>[];
    return Scaffold(
      appBar: AppBar(
        title: Text(
          item.emergency ? 'Emergency request details' : 'Appointment details',
        ),
      ),
      body: ContentList(
        children: [
          Text(
            item.statusLabel,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          MessageCard(
            item.submissionPending
                ? 'The server response is not confirmed. Retry the saved request; it will use the same request identifier.'
                : item.localOnly
                ? _localBookingNotice
                : 'Received by the workshop portal. Status below reflects the last successful refresh.',
            icon: Icons.cloud_off_outlined,
          ),
          const SectionTitle('Request'),
          _line('Workshop', item.workshopName),
          if (item.emergency && !item.localOnly)
            _line('Recipient workshops', item.dispatchRecipientCount),
          _line('Service', item.serviceType),
          _line('Scheduled', dateText(item.scheduledAt)),
          _line('Created', dateText(item.createdAt)),
          _line('Notes', item.notes.isEmpty ? 'None' : item.notes),
          if (item.assignedMechanic != null)
            _line('Assigned mechanic', item.assignedMechanic),
          if (item.serviceChecklist case final checklist?) ...[
            const SectionTitle('Workshop service progress'),
            _line(
              'Checklist',
              checklist['completed'] == true ? 'Completed' : 'In progress',
            ),
            for (final task
                in (checklist['tasks'] as List? ?? []).whereType<Map>())
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  task['status'] == 'Completed'
                      ? Icons.check_circle_outline
                      : task['status'] == 'Missing Parts'
                      ? Icons.pause_circle_outline
                      : Icons.pending_outlined,
                ),
                title: Text('${task['description']}'),
                subtitle: Text('${task['status']}'),
              ),
          ],
          if (item.emergency) ...[
            if (item.emergencyStatus != null)
              _line('Emergency status', item.emergencyStatus),
            if (item.bayNumber != null) _line('Workshop bay', item.bayNumber),
            _line(
              'Workshop preference',
              item.workshopMode == WorkshopMode.nearby
                  ? 'Nearby broadcast'
                  : 'Selected workshop',
            ),
            _line('Transport preference', _transportLabel(item.transport)),
            _line(
              'Your estimated arrival',
              item.eta == null ? null : dateText(item.eta!),
            ),
            _line(
              'Triggered by severe fault',
              item.triggeredByFault ? 'Yes' : 'No',
            ),
            _line(
              'GPS consent',
              item.locationConsent ? 'Granted for this draft' : 'Not granted',
            ),
            if (item.locationConsent && item.latitude != null)
              _line(
                'Saved coordinates',
                '${item.latitude!.toStringAsFixed(5)}, ${item.longitude!.toStringAsFixed(5)}',
              ),
          ],
          const SectionTitle('Recorded customer & vehicle'),
          _line('Customer', customer['name']),
          _line('Email', customer['email']),
          _line('License plate', vehicle['plate']),
          _line(
            'Vehicle',
            '${vehicle['make'] ?? ''} ${vehicle['model'] ?? ''} (${vehicle['year'] ?? ''})',
          ),
          _line('Odometer (km)', '${vehicle['mileage'] ?? 'Not recorded'} km'),
          const SectionTitle('Attached diagnostic snapshot'),
          _line(
            'DTCs',
            item.dtcCodes.isEmpty
                ? 'None recorded in attached snapshot'
                : item.dtcCodes.join(', '),
          ),
          if (item.telemetrySnapshot['faultRecordedAt'] != null)
            _line('DTC scan time', item.telemetrySnapshot['faultRecordedAt']),
          if (samples.isEmpty)
            const Text('No locally recorded telemetry samples were available.'),
          ...samples
              .take(24)
              .map(
                (sample) => _line(
                  sample['metric']?.toString() ?? 'Telemetry',
                  '${sample['value']} ${sample['unit'] ?? ''} · ${sample['timestamp']}',
                ),
              ),
          const SizedBox(height: 16),
          if (item.submissionPending &&
              widget.app.bookings is PortalBookingRepository)
            AsyncAction(
              label: 'Retry pending request',
              action: () async {
                final ack =
                    await (widget.app.bookings as PortalBookingRepository)
                        .retryPending(widget.app.ownerId, item);
                if (mounted) setState(() => _booking = ack);
              },
            ),
          if (widget.app.bookings is PortalBookingRepository)
            AsyncAction(
              label: 'Refresh workshop status',
              action: () async {
                await (widget.app.bookings as PortalBookingRepository)
                    .refreshBookings(widget.app.ownerId);
                await _reload();
              },
            ),
          if (item.editable || item.modifiable) ...[
            AsyncAction(
              label: item.localOnly ? 'Edit draft' : 'Change appointment',
              icon: Icons.edit_outlined,
              action: _edit,
            ),
          ],
          if (item.cancellable) ...[
            AsyncAction(
              label: item.localOnly ? 'Cancel draft' : 'Cancel appointment',
              icon: Icons.cancel_outlined,
              action: _cancel,
            ),
          ],
        ],
      ),
    );
  }
}

class BookingFormScreen extends StatefulWidget {
  const BookingFormScreen({
    super.key,
    required this.app,
    this.booking,
    this.emergency = false,
    this.triggeredByFault = false,
  });
  final AppController app;
  final Booking? booking;
  final bool emergency;
  final bool triggeredByFault;
  @override
  State<BookingFormScreen> createState() => _BookingFormScreenState();
}

class _BookingFormScreenState extends State<BookingFormScreen> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _workshop;
  late final TextEditingController _service;
  late final TextEditingController _notes;
  late final Vehicle? _vehicle;
  late DateTime _scheduledAt;
  DateTime? _eta;
  WorkshopMode _mode = WorkshopMode.selected;
  TransportMethod _transport = TransportMethod.flatbed;
  bool _consent = false;
  double? _latitude;
  double? _longitude;
  bool _locating = false;
  String? _locationError;
  bool get _emergency => widget.booking?.emergency ?? widget.emergency;

  @override
  void initState() {
    super.initState();
    final booking = widget.booking;
    _vehicle = widget.app.selectedVehicle;
    _workshop = TextEditingController(
      text: booking?.workshopMode == WorkshopMode.nearby
          ? ''
          : booking?.workshopName ?? '',
    );
    _service = TextEditingController(
      text:
          booking?.serviceType ??
          (_emergency
              ? 'Emergency roadside assistance'
              : 'Routine maintenance'),
    );
    _notes = TextEditingController(text: booking?.notes ?? '');
    _scheduledAt =
        booking?.scheduledAt ?? DateTime.now().add(const Duration(days: 1));
    _eta = booking?.eta;
    _mode = booking?.workshopMode ?? WorkshopMode.selected;
    _transport = booking?.transport ?? TransportMethod.flatbed;
    _consent = booking?.locationConsent ?? false;
    _latitude = booking?.latitude;
    _longitude = booking?.longitude;
  }

  @override
  void dispose() {
    _workshop.dispose();
    _service.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<DateTime?> _pickDateTime(DateTime? previous) async {
    final now = DateTime.now();
    final initial = previous == null || previous.isBefore(now) ? now : previous;
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(now.year + 2, 12, 31),
    );
    if (date == null || !mounted) return null;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null || !mounted) return null;
    final result = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );
    if (!result.isAfter(DateTime.now())) {
      showError(context, 'Choose a future date and time.');
      return null;
    }
    return result;
  }

  Future<void> _pickSchedule() async {
    final date = await _pickDateTime(_scheduledAt);
    if (date != null && mounted) setState(() => _scheduledAt = date);
  }

  Future<void> _pickEta() async {
    final date = await _pickDateTime(_eta);
    if (date != null && mounted) setState(() => _eta = date);
  }

  Future<void> _captureLocation() async {
    if (!_consent) return;
    setState(() {
      _locating = true;
      _locationError = null;
    });
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw StateError(
          'Location services are disabled. Enable them or save without GPS.',
        );
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        throw StateError(
          'GPS permission was not granted. You can save without sharing location.',
        );
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 20),
        ),
      );
      if (!mounted || !_consent) return;
      setState(() {
        _latitude = position.latitude;
        _longitude = position.longitude;
      });
    } catch (error) {
      if (mounted) setState(() => _locationError = error.toString());
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final vehicle = widget.app.selectedVehicle;
    final account = widget.app.user;
    if (vehicle == null || account == null) {
      throw StateError('Select a vehicle and sign in first.');
    }
    if (vehicle.id != _vehicle?.id) {
      throw StateError('The selected vehicle changed. Reopen this form.');
    }
    if (_emergency && (_eta == null || !_eta!.isAfter(DateTime.now()))) {
      throw ArgumentError('Choose your estimated arrival date and time.');
    }
    if (!_emergency && !_scheduledAt.isAfter(DateTime.now())) {
      throw ArgumentError('Choose a future appointment date and time.');
    }
    if (_consent && (_latitude == null || _longitude == null)) {
      throw ArgumentError(
        'Capture GPS coordinates or turn off location sharing.',
      );
    }
    final workshopName = _mode == WorkshopMode.nearby
        ? 'Nearby workshop selection pending portal connection'
        : _workshop.text.trim();
    Booking record;
    if (widget.booking case final booking?) {
      record = booking.copyWith(
        scheduledAt: _emergency ? _eta! : _scheduledAt,
        workshopName: workshopName,
        serviceType: _service.text.trim(),
        notes: _notes.text.trim(),
        workshopMode: _mode,
        transport: _transport,
        eta: _eta,
        locationConsent: _consent,
        latitude: _latitude,
        longitude: _longitude,
        clearLocation: !_consent,
      );
    } else {
      final faults = await widget.app.telemetry.latestFaults(
        account.id,
        vehicle.id,
      );
      final samples = await widget.app.telemetry.samples(
        account.id,
        vehicle.id,
        limit: 24,
      );
      record = Booking.create(
        vehicleId: vehicle.id,
        scheduledAt: _emergency ? _eta! : _scheduledAt,
        workshopName: workshopName,
        serviceType: _service.text.trim(),
        notes: _notes.text.trim(),
        customerSnapshot: {
          'id': account.id,
          'name': account.name,
          'email': account.email,
        },
        vehicleSnapshot: vehicle.toJson(),
        dtcCodes: faults?.codes ?? [],
        telemetrySnapshot: {
          'capturedAt': DateTime.now().toIso8601String(),
          'faultRecordedAt': faults?.timestamp.toIso8601String(),
          'samples': samples.map((sample) => sample.toMap()).toList(),
        },
        emergency: _emergency,
        workshopMode: _mode,
        transport: _transport,
        eta: _eta,
        locationConsent: _consent,
        latitude: _latitude,
        longitude: _longitude,
        triggeredByFault: widget.triggeredByFault,
      );
    }
    if (widget.app.user?.id != account.id) {
      throw StateError('Your account session changed.');
    }
    await widget.app.bookings.save(account.id, record);
    await widget.app.refresh();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Draft saved on this device. Nothing was sent to a workshop.',
          ),
        ),
      );
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final vehicle = _vehicle;
    if (widget.app.bookings is PortalBookingRepository) {
      return PortalBookingForm(
        app: widget.app,
        booking: widget.booking,
        emergency: widget.emergency,
        triggeredByFault: widget.triggeredByFault,
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.booking != null
              ? 'Edit local draft'
              : _emergency
              ? 'Emergency request draft'
              : 'Book maintenance',
        ),
      ),
      body: vehicle == null
          ? const ContentList(
              children: [
                MessageCard('Add and select a vehicle in Settings first.'),
              ],
            )
          : Form(
              key: _form,
              child: ContentList(
                children: [
                  const MessageCard(
                    _localBookingNotice,
                    icon: Icons.cloud_off_outlined,
                  ),
                  if (widget.triggeredByFault)
                    const MessageCard(
                      'A severe recorded fault triggered this workflow. Review the vehicle condition '
                      'and contact assistance directly if needed. This draft does not dispatch help.',
                      icon: Icons.warning_amber,
                    ),
                  Text(
                    vehicle.displayName,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Text(
                    'Odometer: ${vehicle.estimatedOdometerKm.toStringAsFixed(1)} km (${vehicle.mileageEstimated ? 'estimated' : 'manual'})',
                  ),
                  const SizedBox(height: 16),
                  FormFieldInput(
                    _service,
                    _emergency ? 'Requested assistance' : 'Maintenance service',
                  ),
                  DropdownButtonFormField<WorkshopMode>(
                    initialValue: _mode,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Workshop preference',
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: WorkshopMode.selected,
                        child: Text('Selected workshop (manual draft)'),
                      ),
                      DropdownMenuItem(
                        value: WorkshopMode.nearby,
                        child: Text('Nearby workshop (portal required)'),
                      ),
                    ],
                    onChanged: (value) {
                      if (value != null) setState(() => _mode = value);
                    },
                  ),
                  const SizedBox(height: 16),
                  if (_mode == WorkshopMode.selected)
                    FormFieldInput(_workshop, 'Workshop name'),
                  if (_mode == WorkshopMode.nearby)
                    const MessageCard(
                      'Nearby workshop discovery, availability and broadcast require a connected portal. '
                      'This draft saves your preference only; no nearby workshop has been selected.',
                    ),
                  if (!_emergency)
                    Card(
                      child: ListTile(
                        title: const Text('Appointment date & time'),
                        subtitle: Text(dateText(_scheduledAt)),
                        trailing: const Icon(Icons.calendar_month),
                        onTap: _pickSchedule,
                      ),
                    ),
                  if (_emergency) ...[
                    Card(
                      child: ListTile(
                        title: const Text(
                          'Your estimated arrival date & time (required)',
                        ),
                        subtitle: Text(
                          _eta == null ? 'Choose an estimate' : dateText(_eta!),
                        ),
                        trailing: const Icon(Icons.schedule),
                        onTap: _pickEta,
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.only(bottom: 16),
                      child: Text(
                        'This is your estimate, not an ETA from a dispatcher.',
                      ),
                    ),
                    DropdownButtonFormField<TransportMethod>(
                      initialValue: _transport,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Transport preference',
                        border: OutlineInputBorder(),
                      ),
                      items: TransportMethod.values
                          .map(
                            (method) => DropdownMenuItem(
                              value: method,
                              child: Text(_transportLabel(method)),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value != null) setState(() => _transport = value);
                      },
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Include my GPS location'),
                      subtitle: const Text(
                        'Optional. Coordinates are stored in this draft only. Permission is requested only when you tap Capture.',
                      ),
                      value: _consent,
                      onChanged: (value) => setState(() {
                        _consent = value;
                        if (!value) {
                          _latitude = null;
                          _longitude = null;
                          _locationError = null;
                        }
                      }),
                    ),
                    if (_consent) ...[
                      OutlinedButton.icon(
                        onPressed: _locating ? null : _captureLocation,
                        icon: _locating
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.my_location),
                        label: Text(
                          _locating
                              ? 'Capturing location…'
                              : 'Capture one-time GPS location',
                        ),
                      ),
                      if (_latitude != null)
                        Text(
                          'Saved coordinates: ${_latitude!.toStringAsFixed(5)}, ${_longitude!.toStringAsFixed(5)}',
                        ),
                      if (_locationError != null)
                        Text(
                          _locationError!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                    ],
                  ],
                  const SizedBox(height: 16),
                  FormFieldInput(
                    _notes,
                    'Notes (optional)',
                    lines: 4,
                    validator: null,
                  ),
                  MessageCard(
                    widget.booking == null
                        ? 'Your profile, vehicle details, latest recorded DTCs and up to 24 locally saved telemetry samples will be attached when you save. Missing diagnostic data is left empty.'
                        : 'The original customer, vehicle and diagnostic snapshot is retained when this draft is edited.',
                  ),
                  AsyncAction(
                    label: 'Save local draft',
                    icon: Icons.save_outlined,
                    action: _save,
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
    );
  }
}
