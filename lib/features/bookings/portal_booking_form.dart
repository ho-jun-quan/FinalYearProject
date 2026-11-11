import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import 'bookings.dart';
import 'booking_screens.dart';
import 'workshop_picker_screen.dart';
import '../auth/supabase_account_api.dart';

class PortalBookingForm extends StatefulWidget {
  const PortalBookingForm({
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
  State<PortalBookingForm> createState() => _PortalBookingFormState();
}

class _PortalBookingFormState extends State<PortalBookingForm> {
  final _form = GlobalKey<FormState>();
  final _service = TextEditingController();
  final _notes = TextEditingController();
  String? _workshopId;
  String? _slotId;
  String _workshopName = 'Workshop not selected';
  DateTime _when = DateTime.now().add(const Duration(days: 1));
  DateTime? _locationAt;
  double? _lat;
  double? _lon;
  bool _nearby = false;
  bool _consent = false;
  bool _busy = false;
  String? _error;
  Booking? _working;
  bool _awaiting = false;
  bool _etaChosen = false;
  late final int _owner;
  late final String? _vehicleId;
  PortalBookingRepository get portal =>
      widget.app.bookings as PortalBookingRepository;
  bool get emergency => widget.booking?.emergency ?? widget.emergency;
  @override
  void initState() {
    super.initState();
    _owner = widget.app.ownerId;
    _vehicleId = widget.app.selectedVehicle?.id;
    final b = widget.booking;
    _working = b;
    _transport = b?.transport ?? TransportMethod.flatbed;
    _etaChosen = !emergency || b?.eta != null;
    _service.text =
        b?.serviceType ??
        (emergency ? 'Emergency roadside assistance' : 'Routine maintenance');
    _notes.text = b?.notes ?? '';
    _workshopId = b?.workshopId;
    _slotId = b?.slotId;
    _workshopName = b?.workshopName ?? _workshopName;
    _when = b?.scheduledAt ?? _when;
    _nearby = b?.workshopMode == WorkshopMode.nearby;
  }

  @override
  void dispose() {
    _service.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _chooseWorkshop() async {
    final result = await Navigator.push<Workshop>(
      context,
      MaterialPageRoute(
        builder: (_) => WorkshopPickerScreen(portal: portal, ownerId: _owner),
      ),
    );
    if (result != null && mounted) {
      setState(() {
        _workshopId = result.id;
        _workshopName = result.name;
        _slotId = null;
      });
    }
  }

  Future<void> _chooseSlot() async {
    if (_workshopId == null) {
      throw StateError('Choose a workshop first.');
    }
    final result = await Navigator.push<WorkshopSlot>(
      context,
      MaterialPageRoute(
        builder: (_) => WorkshopSlotPickerScreen(
          portal: portal,
          ownerId: _owner,
          workshop: Workshop(
            id: _workshopId!,
            name: _workshopName,
            address: '',
          ),
        ),
      ),
    );
    if (result != null && mounted) {
      setState(() {
        _slotId = result.id;
        _when = result.startsAt;
      });
    }
  }

  Future<void> _chooseTime() async {
    final now = DateTime.now();
    final initial = _when.isAfter(now) ? _when : now;
    final d = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: initial.add(const Duration(days: 730)),
    );
    if (d == null || !mounted) return;
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (t != null && mounted) {
      setState(() {
        _when = DateTime(d.year, d.month, d.day, t.hour, t.minute);
        _etaChosen = true;
      });
    }
  }

  Future<void> _capture() async {
    if (!_consent) throw StateError('Consent to location sharing first.');
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw StateError('Enable location services and retry.');
    }
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) {
      p = await Geolocator.requestPermission();
    }
    if (p == LocationPermission.denied ||
        p == LocationPermission.deniedForever) {
      throw StateError('Location permission was not granted.');
    }
    final v = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.medium,
        timeLimit: Duration(seconds: 20),
      ),
    );
    if (mounted && _consent) {
      setState(() {
        _lat = v.latitude;
        _lon = v.longitude;
        _locationAt = DateTime.now().toUtc();
      });
    }
  }

  TransportMethod _transport = TransportMethod.flatbed;
  Future<Booking> _record({required bool submitting}) async {
    if (!(_form.currentState?.validate() ?? false)) {
      throw StateError('Check the request details.');
    }
    final account = widget.app.user;
    final vehicle = widget.app.selectedVehicle;
    if (account?.id != _owner || vehicle?.id != _vehicleId || vehicle == null) {
      throw StateError(
        'The selected account or vehicle changed. Reopen this form.',
      );
    }
    if (!_when.isAfter(DateTime.now())) {
      throw StateError('Choose a future arrival or appointment time.');
    }
    if (submitting && !_nearby && _workshopId == null) {
      throw StateError('Choose a registered workshop.');
    }
    if (submitting && !emergency && _slotId == null) {
      throw StateError('Choose an available appointment slot.');
    }
    if (submitting &&
        emergency &&
        _nearby &&
        (!_consent ||
            _locationAt == null ||
            DateTime.now().difference(_locationAt!).inMinutes >= 10)) {
      throw StateError('Capture a fresh GPS location before broadcasting.');
    }
    if (emergency && !_etaChosen) {
      throw StateError('Choose your estimated arrival date and time.');
    }
    final diag = await widget.app.captureBookingDiagnostics(_owner, vehicle.id);
    final base =
        _working ??
        Booking.create(
          vehicleId: vehicle.id,
          scheduledAt: _when,
          workshopName: _workshopName,
          customerSnapshot: {
            'name': account!.name,
            'email': account.email,
            'phone': account.phone,
          },
          vehicleSnapshot: vehicle.toJson(),
          emergency: emergency,
          triggeredByFault: widget.triggeredByFault,
        );
    return _working = base.copyWith(
      scheduledAt: _when,
      workshopName: _nearby ? 'Nearby workshops' : _workshopName,
      workshopId: _workshopId,
      slotId: _slotId,
      serviceType: _service.text.trim(),
      notes: _notes.text.trim(),
      customerSnapshot: {
        'name': account!.name,
        'email': account.email,
        'phone': account.phone,
      },
      vehicleSnapshot: vehicle.toJson(),
      dtcCodes: List<String>.from(diag['dtcCodes'] as List),
      telemetrySnapshot: Map<String, Object?>.from(
        diag['telemetrySnapshot'] as Map,
      ),
      workshopMode: _nearby ? WorkshopMode.nearby : WorkshopMode.selected,
      transport: _transport,
      eta: emergency ? _when : null,
      locationConsent: _consent,
      latitude: _lat,
      longitude: _lon,
      locationRecordedAt: _locationAt,
      clearLocation: !_consent,
      clearWorkshop: _nearby,
    );
  }

  Future<void> _submit() async {
    late Booking ack;
    try {
      if (_awaiting) {
        ack = await portal.retryPending(_owner, _working!);
      } else {
        final b = await _record(submitting: true);
        if (widget.booking?.remoteId == null) {
          await widget.app.bookings.save(_owner, b);
        }
        _awaiting = true;
        ack = widget.booking?.remoteId != null
            ? await portal.updateBooking(_owner, b)
            : await portal.submit(_owner, b);
      }
    } on SupabaseAccountApiException catch (e) {
      if (e.status >= 400 && e.status < 500) _awaiting = false;
      rethrow;
    }
    if (!mounted) return;
    if (widget.app.user?.id != _owner ||
        widget.app.selectedVehicle?.id != _vehicleId) {
      throw StateError(
        'The selected account or vehicle changed. Refresh appointments.',
      );
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ack.emergency
              ? 'Request received by ${ack.dispatchRecipientCount} workshop(s). Awaiting acceptance.'
              : 'Appointment request received. Awaiting workshop approval.',
        ),
      ),
    );
    await Navigator.pushReplacement(
      context,
      MaterialPageRoute<void>(
        builder: (_) => BookingDetailScreen(app: widget.app, booking: ack),
      ),
    );
  }

  Future<void> _saveDraft() async {
    final b = await _record(submitting: false);
    await widget.app.bookings.save(_owner, b);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Draft saved on this device. It has not been submitted.',
          ),
        ),
      );
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          emergency
              ? 'Emergency service request'
              : widget.booking?.remoteId != null
              ? 'Change appointment'
              : 'Book service',
        ),
      ),
      body: Form(
        key: _form,
        child: ContentList(
          children: [
            if (_busy) const LinearProgressIndicator(),
            if (_error != null) MessageCard(_error!),
            if (_awaiting)
              const MessageCard(
                'Confirmation is pending. Retrying sends the same saved request, not a new appointment.',
              ),
            const MessageCard(
              'Requests are sent only when you submit. The workshop must accept before a service is confirmed.',
            ),
            if (emergency)
              const MessageCard(
                'For immediate danger, contact emergency services or roadside assistance. A request does not guarantee that assistance is on its way.',
              ),
            TextFormField(
              controller: _service,
              enabled: !_busy && !_awaiting,
              decoration: const InputDecoration(labelText: 'Requested service'),
              validator: (v) => v == null || v.trim().isEmpty
                  ? 'Enter the requested service.'
                  : v.length > 160
                  ? 'Use at most 160 characters.'
                  : null,
            ),
            if (emergency)
              SwitchListTile(
                title: const Text('Broadcast to nearby workshops (25 km)'),
                value: _nearby,
                onChanged: _busy || _awaiting
                    ? null
                    : (v) => setState(() => _nearby = v),
              ),
            if (!_nearby)
              OutlinedButton(
                onPressed: _busy || _awaiting
                    ? null
                    : () => _run(_chooseWorkshop),
                child: Text(
                  _workshopId == null
                      ? 'Choose registered workshop'
                      : _workshopName,
                ),
              ),
            if (!emergency)
              OutlinedButton(
                onPressed: _busy || _awaiting || _workshopId == null
                    ? null
                    : () => _run(_chooseSlot),
                child: Text(
                  _slotId == null
                      ? 'Choose available slot'
                      : dateText(_when.toLocal()),
                ),
              ),
            if (emergency || _slotId == null)
              TextButton(
                onPressed: _busy || _awaiting ? null : () => _run(_chooseTime),
                child: Text(
                  emergency && !_etaChosen
                      ? 'Choose estimated arrival time'
                      : '${emergency ? 'Estimated arrival' : 'Draft date'}: ${dateText(_when)}',
                ),
              ),
            if (emergency) ...[
              DropdownButtonFormField<TransportMethod>(
                initialValue: _transport,
                decoration: const InputDecoration(
                  labelText: 'Transport method',
                ),
                items: TransportMethod.values
                    .map(
                      (v) => DropdownMenuItem(
                        value: v,
                        child: Text(switch (v) {
                          TransportMethod.ownPower => 'Own power',
                          TransportMethod.flatbed => 'Flatbed tow truck',
                          TransportMethod.wheelLift => 'Wheel-lift tow truck',
                          TransportMethod.strap => 'Tow strap',
                        }),
                      ),
                    )
                    .toList(),
                onChanged: _busy || _awaiting
                    ? null
                    : (v) => setState(() => _transport = v!),
              ),
              CheckboxListTile(
                title: const Text(
                  'Share this one-time GPS location with recipient workshops',
                ),
                value: _consent,
                onChanged: _busy || _awaiting
                    ? null
                    : (v) => setState(() {
                        _consent = v ?? false;
                        if (!_consent) {
                          _lat = null;
                          _lon = null;
                          _locationAt = null;
                        }
                      }),
              ),
              OutlinedButton(
                onPressed: _busy || _awaiting || !_consent
                    ? null
                    : () => _run(_capture),
                child: const Text('Capture GPS location'),
              ),
              if (_locationAt != null)
                Text(
                  'Location captured at ${dateText(_locationAt!.toLocal())}',
                ),
            ],
            TextFormField(
              controller: _notes,
              enabled: !_busy && !_awaiting,
              maxLines: 3,
              maxLength: 4000,
              decoration: const InputDecoration(labelText: 'Notes (optional)'),
            ),
            const MessageCard(
              'Valid live readings up to 30 seconds old are attached. Unavailable diagnostics remain empty; historical readings are not presented as current.',
            ),
            FilledButton(
              onPressed: _busy ? null : () => _run(_submit),
              child: Text(
                _awaiting
                    ? 'Retry pending request'
                    : widget.booking?.remoteId != null
                    ? 'Submit changes for approval'
                    : emergency
                    ? 'Send emergency request'
                    : 'Submit appointment',
              ),
            ),
            if (widget.booking?.remoteId == null)
              TextButton(
                onPressed: _busy || _awaiting ? null : () => _run(_saveDraft),
                child: const Text('Save local draft'),
              ),
          ],
        ),
      ),
    ),
  );
}
