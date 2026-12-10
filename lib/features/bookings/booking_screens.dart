import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../auth/account_gate.dart';
import '../../core/widgets/common.dart';
import '../vehicles/vehicles.dart';
import 'bookings.dart';
import 'emergency_journey.dart';
import 'emergency_journey_widgets.dart';
import 'portal_booking_form.dart';
import 'service_request_checklist.dart';

String _transportLabel(TransportMethod method) => method.label;

const _localBookingNotice =
    'Stored on this device only. The Online Workshop Portal is not connected; '
    'no workshop has received this booking and emergency dispatch is unavailable.';

String _appointmentTime(Booking booking) =>
    '${booking.workshopLocalStart == null ? dateText(booking.scheduledAt) : workshopDateText(booking.workshopLocalStart!)}'
    '${booking.workshopTimeZone == null ? '' : ' · ${booking.workshopTimeZone}'}';

class BookingListScreen extends StatelessWidget {
  const BookingListScreen({
    super.key,
    required this.app,
    this.emergency = false,
  });
  final AppController app;
  final bool emergency;
  @override
  Widget build(BuildContext context) => AccountGate(
    app: app,
    builder: (_) => _BookingListScreenContent(app: app, emergency: emergency),
  );
}

class _BookingListScreenContent extends StatefulWidget {
  const _BookingListScreenContent({required this.app, this.emergency = false});
  final AppController app;
  final bool emergency;
  @override
  State<_BookingListScreenContent> createState() => _BookingListScreenState();
}

class _BookingListScreenState extends State<_BookingListScreenContent> {
  List<Booking>? _items;
  Object? _loadError;
  String? _syncError;
  bool _refreshing = true;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    if (!mounted) return;
    final generation = ++_loadGeneration;
    bool isCurrent() => mounted && generation == _loadGeneration;
    List<Booking> visible(List<Booking> bookings) => bookings
        .where((booking) => booking.emergency == widget.emergency)
        .toList();

    final owner = widget.app.ownerId;
    final vehicle = widget.app.selectedVehicle;
    final repo = widget.app.bookings;
    final portal = repo is PortalBookingRepository
        ? repo as PortalBookingRepository
        : null;
    setState(() {
      _refreshing = true;
      _loadError = null;
      _syncError = null;
    });
    try {
      try {
        final cached = portal == null && vehicle == null
            ? <Booking>[]
            : await repo.list(
                owner,
                vehicleId: portal == null ? vehicle?.id : null,
              );
        if (!isCurrent()) return;
        setState(() => _items = visible(cached));
      } catch (e) {
        if (!isCurrent()) return;
        setState(() => _loadError = e);
      }
      if (portal == null) return;
      try {
        final refreshed = await portal.refreshBookings(owner);
        if (!isCurrent()) return;
        setState(() {
          _items = visible(refreshed);
          _loadError = null;
        });
      } catch (e) {
        if (!isCurrent()) return;
        setState(
          () => _syncError =
              'Unable to refresh workshop status. Showing saved records. $e',
        );
      }
    } finally {
      if (isCurrent()) setState(() => _refreshing = false);
    }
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
        '${booking.serviceType}\n${_appointmentTime(booking)}\n${booking.statusLabel}',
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

  Widget _bookingSection(String title, List<Booking> items, String empty) =>
      SliverList.builder(
        itemCount: items.isEmpty ? 2 : items.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) return SectionTitle(title);
          if (items.isEmpty) return MessageCard(empty);
          return _bookingTile(items[index - 1]);
        },
      );

  Widget _buildBookings(Vehicle? vehicle, bool hasPortal) {
    final items = _items;
    if (_refreshing && (items == null || items.isEmpty)) {
      return const Center(child: CircularProgressIndicator());
    }
    if (items == null) {
      return ContentList(
        children: [
          MessageCard(
            'Could not load bookings: $_loadError',
            action: TextButton(
              onPressed: _reload,
              child: const LocalizedText('Retry'),
            ),
          ),
        ],
      );
    }
    final now = DateTime.now();
    final upcoming = <Booking>[];
    final history = <Booking>[];
    for (final item in items) {
      final target = item.isHistory || item.scheduledAt.isBefore(now)
          ? history
          : upcoming;
      target.add(item);
    }
    upcoming.sort((a, b) => a.scheduledAt.compareTo(b.scheduledAt));
    return RefreshIndicator(
      onRefresh: _reload,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.all(20),
                sliver: SliverMainAxisGroup(
                  slivers: [
                    SliverList.list(
                      children: [
                        Text(
                          hasPortal
                              ? 'Appointments for all your vehicles'
                              : vehicle!.displayName,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        MessageCard(
                          hasPortal
                              ? 'Saved drafts stay on this device until submitted. Refresh to retrieve workshop responses.'
                              : _localBookingNotice,
                          icon: Icons.cloud_off_outlined,
                        ),
                        if (_refreshing) const LinearProgressIndicator(),
                        if (_syncError != null) MessageCard(_syncError!),
                        if (_loadError != null)
                          MessageCard('Could not load bookings: $_loadError'),
                        if (widget.emergency)
                          const MessageCard(
                            'For urgent danger, use your local emergency number or contact roadside assistance directly. '
                            'A local emergency draft does not contact a dispatcher.',
                            icon: Icons.warning_amber,
                          ),
                      ],
                    ),
                    _bookingSection(
                      'Upcoming',
                      upcoming,
                      'No upcoming local drafts.',
                    ),
                    _bookingSection(
                      'Past drafts & history',
                      history,
                      'No past or cancelled records.',
                    ),
                    const SliverToBoxAdapter(child: SizedBox(height: 96)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final vehicle = widget.app.selectedVehicle;
    final hasPortal = widget.app.bookings is PortalBookingRepository;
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
            tooltip: CarCareLocale.text('Refresh'),
            onPressed: _reload,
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
      body: vehicle == null && !hasPortal
          ? const ContentList(
              children: [
                MessageCard(
                  'Add and select a vehicle in Settings before creating a request.',
                ),
              ],
            )
          : _buildBookings(vehicle, hasPortal),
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
    widget.app.emergencyJourneys.addListener(_journeyChanged);
  }

  void _journeyChanged() {
    if (!mounted) return;
    final item = widget.app.emergencyJourneys.bookings[_booking.id];
    if (item != null) setState(() => _booking = item);
  }

  @override
  void dispose() {
    widget.app.emergencyJourneys.removeListener(_journeyChanged);
    super.dispose();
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
    await widget.app.emergencyJourneys.refresh();
    await widget.app.refresh();
    await _reload();
  }

  Widget _line(String label, Object? value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Text('$label: ${value ?? 'Not recorded'}'),
  );
  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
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
          _line('Scheduled', _appointmentTime(item)),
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
              'Estimated arrival',
              item.eta == null
                  ? item.workshopId == null &&
                            item.workshopMode == WorkshopMode.nearby
                        ? 'Calculated after workshop acceptance'
                        : 'Currently unavailable'
                  : dateText(item.eta!),
            ),
            _line(
              'Triggered by severe fault',
              item.triggeredByFault ? 'Yes' : 'No',
            ),
            _line(
              'GPS consent',
              item.locationConsent
                  ? 'Granted for arrival updates'
                  : 'Not granted',
            ),
            if (item.locationConsent && item.latitude != null)
              _line(
                'Saved coordinates',
                '${item.latitude!.toStringAsFixed(5)}, ${item.longitude!.toStringAsFixed(5)}',
              ),
          ],
          if (item.emergency && !item.localOnly)
            EmergencyJourneyPanel(
              controller: widget.app.emergencyJourneys,
              booking: item,
            ),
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
            const LocalizedText(
              'No locally recorded telemetry samples were available.',
            ),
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

class FaultEmergencyAction extends StatelessWidget {
  const FaultEmergencyAction({
    super.key,
    required this.app,
    required this.ownerId,
    required this.vehicleId,
    required this.presented,
    this.dismissDialog = false,
  });

  final AppController app;
  final int ownerId;
  final String vehicleId;
  final Map<String, int> presented;
  final bool dismissDialog;

  bool get _matchesVehicle =>
      app.ownerId == ownerId &&
      app.selectedVehicle?.id == vehicleId &&
      app.diagnostics.boundOwnerId == ownerId &&
      app.diagnostics.boundVehicleId == vehicleId;

  @override
  Widget build(BuildContext context) => AsyncAction(
    label: 'Request emergency assistance',
    icon: Icons.emergency_outlined,
    action: () async {
      if (!_matchesVehicle) return;
      final navigator = Navigator.of(context);
      final route = ModalRoute.of(context);
      final signedIn = app.user != null;
      await app.diagnostics.acknowledgeFault(presented: presented);
      if (!navigator.mounted || route?.isCurrent != true || !_matchesVehicle) {
        return;
      }
      if (dismissDialog) navigator.pop();
      await navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => BookingFormScreen(
            app: app,
            emergency: true,
            triggeredByFault: signedIn,
          ),
        ),
      );
    },
  );
}

class BookingFormScreen extends StatelessWidget {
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
  Widget build(BuildContext context) => AccountGate(
    app: app,
    builder: (_) => _BookingFormScreenContent(
      app: app,
      booking: booking,
      emergency: emergency,
      triggeredByFault: triggeredByFault,
    ),
  );
}

class _BookingFormScreenContent extends StatefulWidget {
  const _BookingFormScreenContent({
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
  State<_BookingFormScreenContent> createState() => _BookingFormScreenState();
}

class _BookingFormScreenState extends State<_BookingFormScreenContent> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _workshop;
  late final TextEditingController _service;
  late final TextEditingController _notes;
  Vehicle? _vehicle;
  late DateTime _scheduledAt;
  WorkshopMode _mode = WorkshopMode.selected;
  TransportMethod _transport = TransportMethod.drive;
  bool _consent = false;
  double? _latitude;
  double? _longitude;
  DateTime? _locationAt;
  final _selectedItems = <String, String>{};
  Booking? _draft;
  bool _locating = false;
  String? _locationError;
  bool get _emergency => widget.booking?.emergency ?? widget.emergency;

  @override
  void initState() {
    super.initState();
    final booking = widget.booking;
    _draft = booking;
    _selectedItems.addAll(booking?.selectedMaintenanceItems ?? {});
    widget.app.addListener(_appChanged);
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
    _notes = TextEditingController(
      text: booking?.additionalNotes ?? booking?.notes ?? '',
    );
    _scheduledAt =
        booking?.scheduledAt ?? DateTime.now().add(const Duration(days: 1));
    _mode = booking?.workshopMode ?? WorkshopMode.selected;
    _transport = booking?.transport.selection ?? TransportMethod.drive;
    _consent = booking?.locationConsent ?? false;
    _latitude = booking?.latitude;
    _longitude = booking?.longitude;
    _locationAt = booking?.locationRecordedAt;
  }

  void _appChanged() {
    if (!mounted) return;
    setState(() {
      final vehicle = widget.app.selectedVehicle;
      if (vehicle?.id != _vehicle?.id) {
        _vehicle = vehicle;
        _selectedItems.clear();
        _draft = null;
      }
    });
  }

  @override
  void dispose() {
    widget.app.removeListener(_appChanged);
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

  Future<void> _captureLocation() async {
    if (!_consent) return;
    setState(() {
      _locating = true;
      _locationError = null;
    });
    try {
      final position = await EmergencyRouting.currentPosition(
        requestPermission: true,
      );
      if (!mounted || !_consent) return;
      setState(() {
        _latitude = position.latitude;
        _longitude = position.longitude;
        _locationAt = position.timestamp.toUtc();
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
    if (!_emergency && !_scheduledAt.isAfter(DateTime.now())) {
      throw ArgumentError('Choose a future appointment date and time.');
    }
    if (_emergency && _consent) await _captureLocation();
    final shareLocation =
        _consent && EmergencyRouting.validCoordinates(_latitude, _longitude);
    final workshopName = _mode == WorkshopMode.nearby
        ? 'Nearby workshop selection pending portal connection'
        : _workshop.text.trim();
    final notes = _emergency
        ? _notes.text.trim()
        : serviceRequestNotes(_selectedItems, _notes.text);
    if (notes.length > 4000) {
      throw ArgumentError(
        'Use at most 4000 characters including selected items.',
      );
    }
    Booking record;
    if (_draft case final booking?) {
      record = booking.copyWith(
        scheduledAt: _emergency ? DateTime.now() : _scheduledAt,
        workshopName: workshopName,
        serviceType: _service.text.trim(),
        notes: notes,
        selectedMaintenanceItems: _emergency ? {} : _selectedItems,
        additionalNotes: _notes.text.trim(),
        workshopMode: _mode,
        transport: _transport,
        clearEta: _emergency,
        locationConsent: shareLocation,
        latitude: _latitude,
        longitude: _longitude,
        locationRecordedAt: _locationAt,
        clearLocation: !_consent,
      );
    } else {
      final diag = await widget.app.captureBookingDiagnostics(
        account.id,
        vehicle.id,
      );
      record = Booking.create(
        vehicleId: vehicle.id,
        scheduledAt: _emergency ? DateTime.now() : _scheduledAt,
        workshopName: workshopName,
        serviceType: _service.text.trim(),
        notes: notes,
        selectedMaintenanceItems: _emergency ? {} : _selectedItems,
        additionalNotes: _notes.text.trim(),
        customerSnapshot: {
          'id': account.id,
          'name': account.name,
          'email': account.email,
        },
        vehicleSnapshot: vehicle.toJson(),
        dtcCodes: List<String>.from(diag['dtcCodes'] as List),
        telemetrySnapshot: Map<String, Object?>.from(
          diag['telemetrySnapshot'] as Map,
        ),
        emergency: _emergency,
        workshopMode: _mode,
        transport: _transport,
        locationConsent: shareLocation,
        latitude: _latitude,
        longitude: _longitude,
        triggeredByFault: widget.triggeredByFault,
      ).copyWith(locationRecordedAt: _locationAt);
    }
    if (widget.app.user?.id != account.id ||
        widget.app.selectedVehicle?.id != vehicle.id) {
      throw StateError('Your account session changed.');
    }
    await widget.app.bookings.save(account.id, record);
    await widget.app.refresh();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: LocalizedText(
            'Draft saved on this device. Nothing was sent to a workshop.',
          ),
        ),
      );
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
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
                    decoration: InputDecoration(
                      labelText: CarCareLocale.text('Workshop preference'),
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: WorkshopMode.selected,
                        child: LocalizedText(
                          'Selected workshop (manual draft)',
                        ),
                      ),
                      DropdownMenuItem(
                        value: WorkshopMode.nearby,
                        child: LocalizedText(
                          'Nearby workshop (portal required)',
                        ),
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
                        title: const LocalizedText('Appointment date & time'),
                        subtitle: Text(dateText(_scheduledAt)),
                        trailing: const Icon(Icons.calendar_month),
                        onTap: _pickSchedule,
                      ),
                    ),
                  if (_emergency) ...[
                    const Padding(
                      padding: EdgeInsets.only(bottom: 16),
                      child: LocalizedText(
                        'Arrival is calculated automatically when a registered workshop accepts your online request.',
                      ),
                    ),
                    EmergencyTransportOptions(
                      value: _transport,
                      onChanged: (value) => setState(() => _transport = value),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const LocalizedText('Include my GPS location'),
                      subtitle: const LocalizedText(
                        'Optional. GPS is captured when saving; coordinates are stored in this draft only.',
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
                  if (!_emergency)
                    ServiceRequestChecklist(
                      app: widget.app,
                      selected: _selectedItems,
                      onChanged: (id, name, checked) => setState(() {
                        if (checked) {
                          _selectedItems[id] = name;
                        } else {
                          _selectedItems.remove(id);
                        }
                      }),
                    ),
                  FormFieldInput(
                    _notes,
                    'Notes (optional)',
                    lines: 4,
                    validator: null,
                  ),
                  const MessageCard(
                    'DTCs and live vehicle readings are automatically shared with the workshop.',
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
