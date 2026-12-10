import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

import '../../core/widgets/common.dart';
import '../auth/auth_repository.dart';
import 'bookings.dart';
import 'workshop_map_view.dart';

class WorkshopPickerScreen extends StatefulWidget {
  const WorkshopPickerScreen({
    super.key,
    required this.portal,
    required this.ownerId,
    this.latitude,
    this.longitude,
    this.selectedWorkshopId,
  });

  final PortalBookingRepository portal;
  final int ownerId;
  final double? latitude;
  final double? longitude;
  final String? selectedWorkshopId;

  @override
  State<WorkshopPickerScreen> createState() => _WorkshopPickerScreenState();
}

class _WorkshopPickerScreenState extends State<WorkshopPickerScreen> {
  late Future<List<Workshop>> _future;
  String _query = '';
  bool _favouritesOnly = false;
  bool _showMap = false;
  String? _previewWorkshopId;
  final Set<String> _favourites = {};
  final Set<String> _saving = {};
  double? _latitude;
  double? _longitude;
  bool _locating = false;
  String? _locationMessage;

  @override
  void initState() {
    super.initState();
    _previewWorkshopId = widget.selectedWorkshopId;
    _future = _load();
    if (_validCoordinates(widget.latitude, widget.longitude)) {
      _latitude = widget.latitude;
      _longitude = widget.longitude;
    } else {
      _locate();
    }
  }

  bool _validCoordinates(double? latitude, double? longitude) =>
      latitude != null &&
      longitude != null &&
      latitude.isFinite &&
      longitude.isFinite &&
      latitude.abs() <= 90 &&
      longitude.abs() <= 180;

  Future<List<Workshop>> _load() async {
    // Load the full directory while GPS is pending. Sorting stays on the device
    // and does not grant consent to share a location with a workshop.
    final workshops = await widget.portal.workshops(widget.ownerId);
    if (mounted) {
      _favourites
        ..clear()
        ..addAll(workshops.where((w) => w.isFavourite).map((w) => w.id));
    }
    return workshops;
  }

  Future<void> _locate() async {
    if (_locating) return;
    setState(() {
      _locating = true;
      _locationMessage = null;
    });
    String? message;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw StateError('Turn on device location, then retry.');
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.deniedForever) {
        throw StateError(
          'Enable location permission in device settings, then retry.',
        );
      }
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) {
        throw StateError('Location permission was not granted.');
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 15),
        ),
      );
      if (!_validCoordinates(position.latitude, position.longitude)) {
        throw StateError('Your current location is unavailable.');
      }
      if (!mounted) return;
      _latitude = position.latitude;
      _longitude = position.longitude;
    } on StateError catch (error) {
      message = error.message;
    } catch (_) {
      message = 'Your current location is unavailable. Please retry.';
    } finally {
      if (mounted) {
        setState(() {
          _locating = false;
          _locationMessage = message;
        });
      }
    }
  }

  List<Workshop> _sorted(List<Workshop> workshops) =>
      workshops.map((workshop) {
        final distance =
            _validCoordinates(_latitude, _longitude) &&
                _validCoordinates(workshop.latitude, workshop.longitude)
            ? Geolocator.distanceBetween(
                    _latitude!,
                    _longitude!,
                    workshop.latitude!,
                    workshop.longitude!,
                  ) /
                  1000
            : null;
        return Workshop(
          id: workshop.id,
          name: workshop.name,
          address: workshop.address,
          latitude: workshop.latitude,
          longitude: workshop.longitude,
          distanceKm: distance,
          isFavourite: _favourites.contains(workshop.id),
          openingTime: workshop.openingTime,
          closingTime: workshop.closingTime,
          slotCapacity: workshop.slotCapacity,
          timeZone: workshop.timeZone,
        );
      }).toList()..sort((a, b) {
        // Unknown distances stay selectable, after workshops with known distances.
        final distanceOrder = (a.distanceKm ?? double.infinity).compareTo(
          b.distanceKm ?? double.infinity,
        );
        if (distanceOrder != 0) return distanceOrder;
        final nameOrder = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return nameOrder != 0 ? nameOrder : a.id.compareTo(b.id);
      });

  Future<void> _toggleFavourite(Workshop workshop) async {
    if (_saving.contains(workshop.id)) return;
    final favourite = !_favourites.contains(workshop.id);
    setState(() => _saving.add(workshop.id));
    try {
      await widget.portal.setWorkshopFavourite(
        widget.ownerId,
        workshop.id,
        favourite,
      );
      if (!mounted) return;
      setState(() {
        if (favourite) {
          _favourites.add(workshop.id);
        } else {
          _favourites.remove(workshop.id);
        }
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: LocalizedText('Could not save your favourite. Please try again.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving.remove(workshop.id));
    }
  }

  void _selectWorkshop(Workshop workshop) =>
      Navigator.of(context).pop(workshop);

  Widget _workshopCard(Workshop workshop, {bool mapPreview = false}) => Card(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          selected: workshop.id == _previewWorkshopId,
          title: Text(workshop.name),
          subtitle: Text(
            [
              workshop.address,
              if (workshop.distanceKm case final distance?)
                '${distance.toStringAsFixed(1)} km away'
              else if (!_validCoordinates(
                workshop.latitude,
                workshop.longitude,
              ))
                'Distance unavailable (workshop location not provided)'
              else
                'Distance unavailable',
              if (mapPreview)
                workshop.isFavourite
                    ? 'Favourite workshop'
                    : 'Not in favourites',
            ].join('\n'),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: workshop.isFavourite
                    ? 'Remove ${workshop.name} from favourites'
                    : 'Favourite ${workshop.name}',
                isSelected: workshop.isFavourite,
                icon: const Icon(Icons.favorite_border),
                selectedIcon: const Icon(Icons.favorite),
                onPressed: _saving.contains(workshop.id)
                    ? null
                    : () => _toggleFavourite(workshop),
              ),
              if (!mapPreview) const Icon(Icons.chevron_right),
            ],
          ),
          onTap: mapPreview ? null : () => _selectWorkshop(workshop),
        ),
        if (mapPreview)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: FilledButton.icon(
              onPressed: () => _selectWorkshop(workshop),
              icon: const Icon(Icons.check),
              label: const LocalizedText('Select workshop'),
            ),
          ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 2,
    child: Builder(
      builder: (context) => Scaffold(
        appBar: AppBar(
          title: const LocalizedText('Choose a registered workshop'),
          bottom: TabBar(
            onTap: (index) {
              FocusScope.of(context).unfocus();
              setState(() => _showMap = index == 1);
            },
            tabs: const [
              Tab(icon: Icon(Icons.list), text: 'List'),
              Tab(icon: Icon(Icons.map_outlined), text: 'Map'),
            ],
          ),
        ),
        body: SafeArea(
          top: false,
          child: LayoutBuilder(
            builder: (context, constraints) => Column(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: constraints.maxHeight * 0.5,
                  ),
                  child: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) =>
                                FocusScope.of(context).unfocus(),
                            decoration: InputDecoration(
                              labelText: CarCareLocale.text('Search workshops'),
                              prefixIcon: Icon(Icons.search),
                              border: OutlineInputBorder(),
                            ),
                            onChanged: (value) => setState(
                              () => _query = value.trim().toLowerCase(),
                            ),
                          ),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: FilterChip(
                              label: const LocalizedText('Favourites only'),
                              selected: _favouritesOnly,
                              onSelected: (value) =>
                                  setState(() => _favouritesOnly = value),
                            ),
                          ),
                          if (_locating) ...[
                            const LinearProgressIndicator(),
                            const LocalizedText(
                              'Finding your location. You can still choose a workshop.',
                            ),
                          ] else if (_locationMessage != null)
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '$_locationMessage Distances are unavailable.',
                                  ),
                                ),
                                TextButton(
                                  onPressed: _locate,
                                  child: const LocalizedText('Retry location'),
                                ),
                              ],
                            )
                          else
                            const LocalizedText(
                              'Nearest workshops first. Distances are straight-line estimates in kilometres.',
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: FutureBuilder<List<Workshop>>(
                    future: _future,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState != ConnectionState.done) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (snapshot.hasError) {
                        final error = snapshot.error;
                        return ContentList(
                          children: [
                            MessageCard(
                              error is AuthException ? error.message : 'Could not load registered workshops. Check your connection and try again.',
                              action: TextButton(
                                onPressed: () => setState(() {
                                  _future = _load();
                                  // A session check can fail before the next frame attaches
                                  // FutureBuilder. It still renders this future's error.
                                  _future.ignore();
                                }),
                                child: const LocalizedText('Retry'),
                              ),
                            ),
                          ],
                        );
                      }
                      final workshops = _sorted(snapshot.data ?? [])
                          .where(
                            (item) =>
                                (!_favouritesOnly || item.isFavourite) &&
                                (_query.isEmpty ||
                                    '${item.name} ${item.address}'
                                        .toLowerCase()
                                        .contains(_query)),
                          )
                          .toList();
                      final favourites = workshops
                          .where((w) => w.isFavourite)
                          .toList();
                      final others = workshops
                          .where((w) => !w.isFavourite)
                          .toList();
                      if (_showMap) {
                        final mapped = workshops
                            .where(
                              (w) => _validCoordinates(w.latitude, w.longitude),
                            )
                            .toList();
                        final preview = mapped
                            .where((w) => w.id == _previewWorkshopId)
                            .firstOrNull;
                        return WorkshopMapView(
                          workshops: mapped,
                          latitude: _latitude,
                          longitude: _longitude,
                          selectedWorkshopId: preview?.id,
                          selectedWorkshopDetails: preview == null
                              ? null
                              : _workshopCard(preview, mapPreview: true),
                          unmappedCount: workshops.length - mapped.length,
                          onWorkshopTap: (workshop) =>
                              setState(() => _previewWorkshopId = workshop.id),
                          onShowList: () {
                            DefaultTabController.of(context).animateTo(0);
                            setState(() => _showMap = false);
                          },
                        );
                      }
                      return ContentList(
                        children: [
                          if (workshops.isEmpty)
                            const MessageCard(
                              'No registered workshops match your search.',
                            ),
                          const SectionTitle('Favourite Workshops'),
                          if (favourites.isEmpty)
                            Text(
                              _query.isEmpty
                                  ? 'Tap a heart to save a workshop to your favourites.'
                                  : 'No favourite workshops match your search.',
                            ),
                          for (final workshop in favourites)
                            _workshopCard(workshop),
                          const SectionTitle('Registered Workshops'),
                          for (final workshop in others)
                            _workshopCard(workshop),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class WorkshopSlotPickerScreen extends StatefulWidget {
  const WorkshopSlotPickerScreen({
    super.key,
    required this.portal,
    required this.ownerId,
    required this.workshop,
    this.initialDay,
    this.initialStart,
    this.bookingId,
  });

  final PortalBookingRepository portal;
  final int ownerId;
  final Workshop workshop;
  final DateTime? initialDay;
  final DateTime? initialStart;
  final String? bookingId;

  @override
  State<WorkshopSlotPickerScreen> createState() =>
      _WorkshopSlotPickerScreenState();
}

class _WorkshopSlotPickerScreenState extends State<WorkshopSlotPickerScreen>
    with WidgetsBindingObserver {
  Future<WorkshopSlotDay>? _future;
  DateTime? _day;
  Timer? _refreshTimer;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && !_loading && ModalRoute.of(context)?.isCurrent == true) {
        _reload();
      }
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant WorkshopSlotPickerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workshop.id != widget.workshop.id ||
        oldWidget.ownerId != widget.ownerId) {
      if (_day != null) {
        _future = _load();
        _future?.ignore();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && !_loading) _reload();
  }

  Future<WorkshopSlotDay> _load() async {
    _loading = true;
    try {
      final portal = widget.portal;
      if (portal is ServiceSlotRepository) {
        return await (portal as ServiceSlotRepository).serviceSlots(
          widget.ownerId,
          widget.workshop.id,
          day: _day,
          initialStart: widget.initialStart,
          bookingId: widget.bookingId,
        );
      }
      return WorkshopSlotDay(
        day: _day ?? DateTime.now(),
        timeZone: widget.workshop.timeZone,
        slots: await portal.availableSlots(
          widget.ownerId,
          widget.workshop.id,
          from: _day,
        ),
      );
    } finally {
      _loading = false;
    }
  }

  void _reload({DateTime? day}) {
    if (day == null && _day == null) return;
    setState(() {
      if (day != null) _day = day;
      _future = _load();
      _future?.ignore();
    });
  }

  Future<void> _chooseDay(DateTime shownDay) async {
    final chosen = await showDatePicker(
      context: context,
      initialDate: shownDay,
      firstDate: shownDay.subtract(const Duration(days: 365)),
      lastDate: shownDay.add(const Duration(days: 730)),
    );
    if (chosen != null && mounted) _reload(day: chosen);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const LocalizedText('Choose an available time')),
    body: ContentList(
      children: [
        SectionTitle(widget.workshop.name),
        Text(
          '${widget.workshop.openingTime}–${widget.workshop.closingTime} · One-hour appointments',
        ),
        const LocalizedText('Availability is checked again when you submit.'),
        ListTile(
          title: Text(
            _day == null
                ? 'Select appointment date'
                : '${_day!.year}-${_day!.month.toString().padLeft(2, '0')}-${_day!.day.toString().padLeft(2, '0')}',
          ),
          subtitle: Text('Workshop time: ${widget.workshop.timeZone}'),
          trailing: const Icon(Icons.calendar_month),
          onTap: () => _chooseDay(_day ?? widget.initialDay ?? DateTime.now()),
        ),
        if (_day == null)
          const MessageCard('Select a date to see available timeslots.'),
        if (_future != null)
          FutureBuilder<WorkshopSlotDay>(
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return MessageCard(
                  snapshot.error is AuthException
                      ? (snapshot.error as AuthException).message
                      : 'Could not load available times. Check your connection and try again.',
                  action: TextButton(
                    onPressed: _reload,
                    child: const LocalizedText('Retry'),
                  ),
                );
              }
              final schedule = snapshot.data!;
              final slots = schedule.slots;
              return Column(
                children: [
                  TextButton.icon(
                    onPressed: _reload,
                    icon: const Icon(Icons.refresh),
                    label: const LocalizedText('Refresh availability'),
                  ),
                  if (slots.isEmpty)
                    const MessageCard(
                      'This workshop has no complete one-hour timeslots on this date. Choose another date or workshop.',
                    ),
                  for (final slot in slots)
                    Card(
                      child: ListTile(
                        enabled: slot.selectable,
                        title: Text(
                          workshopDateText(
                            slot.localStartsAt ?? slot.startsAt.toLocal(),
                          ),
                        ),
                        subtitle: Text(
                          'Until ${workshopDateText(slot.localEndsAt ?? slot.endsAt.toLocal())}\n'
                          '${slot.available}${slot.capacity == null ? '' : ' of ${slot.capacity}'} remaining'
                          '${slot.isPast || !slot.startsAt.isAfter(DateTime.now())
                              ? ' · Past time'
                              : slot.available == 0
                              ? ' · Fully booked'
                              : ''}\n'
                          '${slot.timeZoneLabel}',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: slot.selectable
                            ? () {
                                if (!slot.selectable) {
                                  _reload();
                                  return;
                                }
                                Navigator.of(context).pop(slot);
                              }
                            : null,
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
