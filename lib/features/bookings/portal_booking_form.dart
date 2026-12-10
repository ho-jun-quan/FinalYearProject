import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import 'bookings.dart';
import 'service_request_checklist.dart';
import 'emergency_journey.dart';
import 'emergency_journey_widgets.dart';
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
  final _routing = EmergencyRouting();
  Duration? _travelTime;
  DateTime? _eta;
  String? _etaWarning;
  String? _workshopId;
  String? _slotId;
  Workshop? _selectedWorkshop;
  WorkshopSlot? _selectedSlot;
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
  late final int _owner;
  late String? _vehicleId;
  final _selectedItems = <String, String>{};
  bool get _modifying => widget.booking?.remoteId != null;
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
    _transport = b?.transport.selection ?? TransportMethod.drive;
    _eta = b?.eta;
    _service.text =
        b?.serviceType ??
        (emergency ? 'Emergency roadside assistance' : 'Routine maintenance');
    _notes.text = _modifying ? b!.notes : b?.additionalNotes ?? b?.notes ?? '';
    _selectedItems.addAll(b?.selectedMaintenanceItems ?? {});
    widget.app.addListener(_appChanged);
    _workshopId = b?.workshopId;
    _slotId = b?.slotId;
    _workshopName = b?.workshopName ?? _workshopName;
    _when = b?.scheduledAt ?? _when;
    _nearby = b?.workshopMode == WorkshopMode.nearby;
    _consent = emergency;
  }

  void _appChanged() {
    if (!mounted) return;
    setState(() {
      final vehicleId = widget.app.selectedVehicle?.id;
      if (vehicleId != _vehicleId && !_modifying && !_awaiting) {
        _vehicleId = vehicleId;
        _selectedItems.clear();
        _working = null;
      }
    });
  }

  @override
  void dispose() {
    widget.app.removeListener(_appChanged);
    _service.dispose();
    _notes.dispose();
    _routing.close();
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
        builder: (_) => WorkshopPickerScreen(
          portal: portal,
          ownerId: _owner,
          selectedWorkshopId: _workshopId,
        ),
      ),
    );
    if (result != null && mounted) {
      setState(() {
        _workshopId = result.id;
        _workshopName = result.name;
        _slotId = null;
        _selectedSlot = null;
        _selectedWorkshop = result;
        _travelTime = null;
        _eta = null;
      });
      if (emergency && _consent) await _refreshEta();
    }
  }

  Future<void> _chooseSlot() async {
    if (_workshopId == null) {
      throw StateError('Choose a workshop first.');
    }
    final workshop =
        _selectedWorkshop ??
        (await portal.workshops(_owner))
            .where((w) => w.id == _workshopId)
            .firstOrNull;
    if (!mounted) return;
    if (workshop == null) {
      throw StateError(
        'This workshop is not accepting requests. Choose another workshop.',
      );
    }
    final result = await Navigator.push<WorkshopSlot>(
      context,
      MaterialPageRoute(
        builder: (_) => WorkshopSlotPickerScreen(
          portal: portal,
          ownerId: _owner,
          workshop: workshop,
          initialDay:
              _selectedSlot?.scheduleDay ?? _selectedSlot?.localStartsAt,
          initialStart: _slotId == null ? null : _when,
          bookingId: widget.booking?.remoteId,
        ),
      ),
    );
    if (result != null && mounted) {
      setState(() {
        _slotId = result.id;
        _when = result.startsAt;
        _selectedSlot = result;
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
      });
    }
  }

  Future<void> _capture() async {
    if (!_consent) throw StateError('Consent to location sharing first.');
    final v = await EmergencyRouting.currentPosition(
      requestPermission: true,
    );
    if (mounted && _consent) {
      setState(() {
        _lat = v.latitude;
        _lon = v.longitude;
        _locationAt = v.timestamp.toUtc();
      });
    }
  }

  TransportMethod _transport = TransportMethod.drive;
  Future<void> _refreshEta({bool calculateRoute = true}) async {
    try {
      await _capture();
      if (!calculateRoute || !mounted || !_consent || !emergency || _nearby) {
        return;
      }
      final workshop =
          _selectedWorkshop ??
          (await portal.workshops(_owner))
              .where((w) => w.id == _workshopId)
              .firstOrNull;
      if (workshop == null) {
        throw const JourneyException(
          'Choose a workshop to calculate arrival automatically.',
        );
      }
      final duration = await _routing.travelTime(
        _lat!,
        _lon!,
        workshop.latitude,
        workshop.longitude,
      );
      if (!mounted || !_consent) return;
      _travelTime = duration;
      _etaWarning = null;
      _applyEta();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _eta = null;
        _travelTime = null;
        _etaWarning =
            '$error The request can be sent with arrival unavailable.';
      });
    }
  }

  void _applyEta() {
    final duration = _travelTime;
    if (duration == null) return;
    final now = DateTime.now();
    setState(() => _eta = now.add(duration));
  }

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
    if (!emergency && !_when.isAfter(DateTime.now())) {
      throw StateError('Choose a future appointment time.');
    }
    if (submitting && !_nearby && _workshopId == null) {
      throw StateError('Choose a registered workshop.');
    }
    if (submitting && !emergency && _slotId == null) {
      throw StateError('Choose an available appointment slot.');
    }
    if (submitting && emergency) {
      _eta = null;
      _lat = null;
      _lon = null;
      _locationAt = null;
      _etaWarning = null;
      if (_consent) {
        await _refreshEta(calculateRoute: false);
      }
    }
    // Existing appointments only change their workshop and reservation.
    if (_modifying) {
      if (!widget.booking!.modifiable) {
        throw StateError('This appointment can no longer be changed.');
      }
      return _working = widget.booking!.copyWith(
        scheduledAt: _when,
        workshopName: _workshopName,
        workshopId: _workshopId,
        slotId: _slotId,
        workshopTimeZone: _selectedSlot?.timeZone,
        workshopLocalStart: _selectedSlot?.localStartsAt,
      );
    }
    final notes = emergency
        ? _notes.text.trim()
        : serviceRequestNotes(_selectedItems, _notes.text);
    if (notes.length > 4000) {
      throw StateError('Use at most 4000 characters including selected items.');
    }
    final diag = await widget.app.captureBookingDiagnostics(_owner, vehicle.id);
    final base =
        _working ??
        Booking.create(
          vehicleId: vehicle.id,
          scheduledAt: emergency ? DateTime.now() : _when,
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
      scheduledAt: emergency ? DateTime.now() : _when,
      workshopName: _nearby ? 'Nearby workshops' : _workshopName,
      workshopId: _workshopId,
      slotId: _slotId,
      serviceType: _service.text.trim(),
      notes: notes,
      selectedMaintenanceItems: emergency ? {} : _selectedItems,
      additionalNotes: _notes.text.trim(),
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
      eta: emergency ? _eta : null,
      clearEta: emergency && (submitting || _nearby || _eta == null),
      locationConsent: _consent,
      latitude: _lat,
      longitude: _lon,
      locationRecordedAt: _locationAt,
      clearLocation:
          !_consent || !EmergencyRouting.validCoordinates(_lat, _lon),
      clearWorkshop: _nearby,
      clearSlot: !emergency && _slotId == null,
      workshopTimeZone: _selectedSlot?.timeZone,
      workshopLocalStart: _selectedSlot?.localStartsAt,
    );
  }

  Future<void> _submit({
    bool refreshExpiredDiagnostics = true,
    bool gpsConfirmed = false,
  }) async {
    final vehicleId = _vehicleId;
    final hasActiveRequest =
        emergency &&
        (widget.triggeredByFault || widget.booking?.triggeredByFault == true) &&
        !_awaiting &&
        !_modifying &&
        vehicleId != null &&
        hasActiveEmergencyAppointment(
          await widget.app.bookings.list(_owner, vehicleId: vehicleId),
          vehicleId,
        );
    if (!mounted || vehicleId != _vehicleId) return;
    if (hasActiveRequest) {
      setState(() {
        _error = 'An emergency request is already active for this vehicle.';
      });
      return;
    }
    if (emergency &&
        !gpsConfirmed &&
        !_awaiting &&
        !widget.app.prefs.automaticGpsUpdates) {
      if (!await confirmEmergencyGpsSubmission(context, widget.app)) return;
    }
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
    } on BookingNotSubmittedException {
      // The preflight failed before a durable request existed, so the next
      // attempt must check availability again instead of retrying a receipt.
      _awaiting = false;
      rethrow;
    } on SupabaseAccountApiException catch (e) {
      if (e.status >= 400 && e.status < 500) {
        _awaiting = false;
        if (e.code == 'diagnostics_expired' &&
            refreshExpiredDiagnostics &&
            mounted) {
          // The server rejected and rolled back this request. Its receipt was
          // checked first, so only now may a fresh payload/request ID be used.
          await _submit(refreshExpiredDiagnostics: false, gpsConfirmed: true);
          return;
        }
        if (!emergency) await _refreshAvailability(clearUnavailable: true);
      }
      rethrow;
    }
    if (!emergency) await _refreshAvailability();
    if (emergency) {
      await widget.app.emergencyJourneys.start(ack, ownerId: _owner);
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
              ? 'Request saved and available to ${ack.dispatchRecipientCount} workshop(s). '
                    '${ack.status == BookingStatus.approved ? 'Workshop accepted.' : 'Awaiting acceptance.'}'
                    '${ack.workshopId != null && ack.eta == null ? ' Arrival estimate is currently unavailable.' : ''}'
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

  Future<void> _refreshAvailability({bool clearUnavailable = false}) async {
    final current = portal;
    if (_workshopId == null || current is! ServiceSlotRepository) return;
    try {
      final schedule = await (current as ServiceSlotRepository).serviceSlots(
        _owner,
        _workshopId!,
        day: _selectedSlot?.scheduleDay ?? _selectedSlot?.localStartsAt,
        initialStart: _when,
        bookingId: clearUnavailable ? widget.booking?.remoteId : null,
      );
      if (!mounted) return;
      final selected = schedule.slots
          .where((s) => s.startsAt.isAtSameMomentAs(_when))
          .firstOrNull;
      setState(() {
        _selectedSlot = selected;
        if (clearUnavailable && (selected == null || !selected.selectable)) {
          _slotId = null;
        }
      });
    } catch (_) {
      // A refresh failure must not hide the original rejection or a confirmed booking.
    }
  }

  Future<void> _saveDraft() async {
    final b = await _record(submitting: false);
    await widget.app.bookings.save(_owner, b);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: LocalizedText(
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
            if (_etaWarning != null) MessageCard(_etaWarning!),
            if (_awaiting)
              const MessageCard(
                'Confirmation is pending. Retrying sends the same saved request, not a new appointment.',
              ),
            if (emergency)
              const MessageCard(
                'For immediate danger, contact emergency services or roadside assistance. A request does not guarantee that assistance is on its way.',
              ),
            TextFormField(
              controller: _service,
              enabled: !_busy && !_awaiting && !_modifying,
              decoration: InputDecoration(labelText: CarCareLocale.text('Requested service')),
              validator: (v) => v == null || v.trim().isEmpty
                  ? 'Enter the requested service.'
                  : v.length > 160
                  ? 'Use at most 160 characters.'
                  : null,
            ),
            if (emergency)
              SwitchListTile(
                title: const LocalizedText('Broadcast to nearby workshops (25 km)'),
                value: _nearby,
                onChanged: _busy || _awaiting
                    ? null
                    : (v) => setState(() {
                        _nearby = v;
                        _eta = null;
                        _travelTime = null;
                        _etaWarning = null;
                      }),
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
                      : '${workshopDateText(_selectedSlot?.localStartsAt ?? _working?.workshopLocalStart ?? _when.toLocal())}'
                            ' · ${_selectedSlot?.timeZone ?? _working?.workshopTimeZone ?? 'Local time'}',
                ),
              ),
            if (!emergency && _selectedSlot != null)
              Text(
                '${_selectedSlot!.available} places remaining. Availability may change before submission.',
              ),
            if (!emergency && _slotId == null)
              TextButton(
                onPressed: _busy || _awaiting ? null : () => _run(_chooseTime),
                child: Text('Draft date: ${dateText(_when)}'),
              ),
            if (emergency) ...[
              Text(
                _nearby
                    ? 'Arrival is calculated after a workshop accepts.'
                    : _eta == null
                    ? _consent
                          ? 'Arrival will be calculated from GPS automatically.'
                          : 'Arrival is unavailable while location updates are off.'
                    : 'Estimated arrival: ${dateText(_eta!)}',
              ),
              EmergencyTransportOptions(
                value: _transport,
                enabled: !_busy && !_awaiting,
                onChanged: (value) => setState(() => _transport = value),
              ),
              if (_locationAt != null)
                Text(
                  'Location captured at ${dateText(_locationAt!.toLocal())}',
                ),
            ],
            if (!emergency && !_modifying)
              ServiceRequestChecklist(
                app: widget.app,
                selected: _selectedItems,
                enabled: !_busy && !_awaiting,
                onChanged: (id, name, checked) => setState(() {
                  if (checked) {
                    _selectedItems[id] = name;
                  } else {
                    _selectedItems.remove(id);
                  }
                }),
              ),
            TextFormField(
              controller: _notes,
              enabled: !_busy && !_awaiting && !_modifying,
              maxLines: 3,
              maxLength: 4000,
              decoration: InputDecoration(labelText: CarCareLocale.text('Notes (optional)')),
            ),
            const MessageCard(
              'DTCs and live vehicle readings are automatically shared with the workshop.',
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
            TextButton(
              onPressed: _busy ? null : () => Navigator.pop(context),
              child: const LocalizedText('Cancel'),
            ),
            if (widget.booking?.remoteId == null)
              TextButton(
                onPressed: _busy || _awaiting ? null : () => _run(_saveDraft),
                child: const LocalizedText('Save local draft'),
              ),
          ],
        ),
      ),
    ),
  );
}
