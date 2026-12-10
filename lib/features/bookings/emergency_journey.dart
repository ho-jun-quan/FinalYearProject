import 'dart:async';
import '../../l10n/locale_controller.dart';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

import '../../core/storage/record_store.dart';
import 'bookings.dart';

/// One durable session per request. Only acknowledged transmissions advance the
/// displacement origin; a failed write leaves the latest fix queued locally.
class EmergencyJourneyController extends ChangeNotifier {
  EmergencyJourneyController(
    this.repository,
    this.store, {
    Future<Position> Function()? locate,
    Stream<Position> Function()? positions,
    DateTime Function()? now,
    EmergencyRouting? routing,
  }) : _locate = locate ?? EmergencyRouting.currentPosition,
       _positions = positions ?? EmergencyRouting.backgroundPositions,
       _now = now ?? DateTime.now,
       _routing = routing ?? EmergencyRouting();
  final BookingRepository repository;
  final RecordStore store;
  final Future<Position> Function() _locate;
  final Stream<Position> Function() _positions;
  final DateTime Function() _now;
  final EmergencyRouting _routing;
  final Map<String, Booking> bookings = {};
  final Map<String, String> messages = {};
  final Map<String, _GpsSession> _sessions = {};
  final Set<String> _prompted = {};
  StreamSubscription<Position>? _positionSubscription;
  Position? _latestPosition;
  DateTime? _lastEvaluation;
  Timer? _timer;
  int? _owner;
  int _generation = 0;
  bool _foreground = true;
  bool _refreshing = false;
  bool _refreshAgain = false;
  Completer<void>? _refreshDone;
  bool _disposed = false;
  bool automaticUpdates = true;

  static Duration transmissionInterval(double metres) => Duration(
    minutes: metres <= 50
        ? 5
        : metres < 100
        ? 3
        : 1,
  );

  bool isTerminated(Booking booking) =>
      booking.trackingTerminated ||
      booking.isHistory ||
      booking.status == BookingStatus.inProgress ||
      _sessions[booking.id]?.terminated == true;

  void setAutomaticUpdates(bool value) {
    if (automaticUpdates == value || _disposed) return;
    automaticUpdates = value;
    if (!value) {
      unawaited(_positionSubscription?.cancel());
      _positionSubscription = null;
      _latestPosition = null;
    }
    notifyListeners();
    unawaited(refresh());
  }

  void activate(int? owner) {
    if (_owner == owner || _disposed) return;
    _owner = owner;
    _generation++;
    bookings.clear();
    messages.clear();
    _sessions.clear();
    _prompted.clear();
    _latestPosition = null;
    _lastEvaluation = null;
    unawaited(_positionSubscription?.cancel());
    _positionSubscription = null;
    _timer?.cancel();
    if (owner == null || repository is! EmergencyJourneyRepository) return;
    _timer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => unawaited(refresh()),
    );
    unawaited(refresh());
  }

  // GPS continues while minimised. Foreground only gates navigation dialogs.
  void setForeground(bool value) {
    _foreground = value;
    if (value) unawaited(refresh());
  }

  bool _current(int generation) => !_disposed && generation == _generation;

  Booking? get acceptedBroadcast => !_foreground
      ? null
      : bookings.values
            .where(
              (b) =>
                  b.awaitingArrival &&
                  b.workshopMode == WorkshopMode.nearby &&
                  b.workshopId != null &&
                  b.status == BookingStatus.approved &&
                  !_prompted.contains('${b.remoteId}:${b.workshopId}'),
            )
            .firstOrNull;

  Future<void> acknowledgeNavigation(Booking booking) async {
    final owner = _owner;
    if (owner == null) return;
    final key = '${booking.remoteId}:${booking.workshopId}';
    _prompted.add(key);
    await store.put(owner, 'emergencyNavigation', key, {'id': key});
  }

  Future<void> start(Booking booking, {required int ownerId}) async {
    if (_owner != ownerId || !booking.activeEmergency || _disposed) return;
    // Submission already shared this fix once if a workshop was assigned.
    // Restoration can also infer this from the acknowledged booking payload.
    final owner = _owner!;
    final generation = _generation;
    bookings[booking.id] = booking;
    final state = _sessions.putIfAbsent(
      booking.id,
      () => _GpsSession.fromBooking(booking),
    );
    await _save(owner, booking.id, state);
    if (!_current(generation)) return;
    _syncPositionStream(generation);
    unawaited(refresh());
  }

  Future<void> _save(int owner, String id, _GpsSession state) =>
      store.put(owner, 'emergencyGpsSession', id, state.toJson());

  bool _needsGps(Booking b) =>
      b.activeEmergency &&
      !isTerminated(b) &&
      b.locationConsent &&
      (automaticUpdates ||
          _sessions[b.id]?.latest == null && _sessions[b.id]?.sentAt == null);

  void _syncPositionStream(int generation) {
    if (!automaticUpdates || !bookings.values.any(_needsGps)) {
      unawaited(_positionSubscription?.cancel());
      _positionSubscription = null;
      return;
    }
    if (_positionSubscription != null) return;
    _positionSubscription = _positions().listen(
      (position) {
        if (!_current(generation) ||
            !EmergencyRouting.validCoordinates(
              position.latitude,
              position.longitude,
            ) ||
            position.timestamp.isAfter(
              _now().add(const Duration(minutes: 1)),
            ) ||
            position.timestamp.isBefore(
              _now().subtract(const Duration(minutes: 10)),
            )) {
          return;
        }
        if (!automaticUpdates) return;
        _latestPosition = position;
        final owner = _owner;
        var arrived = false;
        if (owner != null) {
          for (final booking in bookings.values.where(_needsGps).toList()) {
            final state = _sessions[booking.id];
            if (state == null ||
                state.latest != null &&
                    !position.timestamp.isAfter(state.latest!.at)) {
              continue;
            }
            state.latest = _GpsFix(
              position.latitude,
              position.longitude,
              position.timestamp.toUtc(),
            );
            _detectArrival(booking, state);
            arrived = arrived || state.terminated;
            unawaited(
              _save(owner, booking.id, state).catchError((Object _) {}),
            );
          }
        }
        if (arrived) {
          _syncPositionStream(generation);
          unawaited(refresh());
        }
        // Native background location events wake iOS when Dart timers are paused.
        if (_lastEvaluation == null ||
            _now().difference(_lastEvaluation!) >= const Duration(minutes: 1)) {
          unawaited(refresh());
        }
      },
      onError: (Object error) {
        if (!_current(generation)) return;
        for (final b in bookings.values.where(_needsGps)) {
          messages[b.id] = 'Background GPS is unavailable. Check device location permissions. Your request remains submitted.';
        }
        unawaited(_positionSubscription?.cancel());
        _positionSubscription = null;
        if (!_disposed) notifyListeners();
      },
    );
  }

  Future<void> refresh() async {
    if (_refreshing) {
      _refreshAgain = true;
      await _refreshDone?.future;
      return;
    }
    if (_disposed ||
        _owner == null ||
        repository is! EmergencyJourneyRepository) {
      return;
    }
    _refreshing = true;
    final done = _refreshDone = Completer<void>();
    final owner = _owner!;
    final generation = _generation;
    try {
      final stored = await store.list(owner, 'emergencyGpsSession');
      if (!_current(generation)) return;
      for (final row in stored) {
        _sessions.putIfAbsent(
          row['id'] as String,
          () => _GpsSession.fromJson(row),
        );
      }
      final seen = await store.list(owner, 'emergencyNavigation');
      if (!_current(generation)) return;
      _prompted.addAll(seen.map((r) => r['id'] as String));
      // Offline refresh must not stop GPS acquisition or discard a queued fix.
      var all = await repository.list(owner);
      if (!_current(generation)) return;
      _loadBookings(all);
      for (final b in bookings.values) {
        _sessions.putIfAbsent(b.id, () => _GpsSession.fromBooking(b));
      }
      _syncPositionStream(generation);
      Position? fix;
      if (bookings.values.any(_needsGps)) {
        try {
          final latest = _latestPosition;
          fix =
              latest != null &&
                  _now().difference(latest.timestamp).abs() <
                      const Duration(minutes: 1)
              ? latest
              : await _locate();
        } catch (error) {
          for (final b in bookings.values.where(_needsGps)) {
            messages[b.id] = '$error Your request remains submitted.';
          }
        }
      }
      if (!_current(generation)) return;
      _lastEvaluation = _now();
      // Persist before attempting any network operation.
      for (final b in bookings.values.toList()) {
        final state = _sessions[b.id]!;
        if (b.trackingTerminated ||
            b.isHistory ||
            b.status == BookingStatus.inProgress) {
          state.terminated = true;
        }
        if (!state.terminated &&
            b.locationConsent &&
            fix != null &&
            (state.latest == null ||
                !fix.timestamp.isBefore(state.latest!.at)) &&
            (automaticUpdates ||
                state.latest == null && state.sentAt == null)) {
          state.latest = _GpsFix(
            fix.latitude,
            fix.longitude,
            fix.timestamp.toUtc(),
          );
        }
        _detectArrival(b, state);
        await _save(owner, b.id, state);
        if (!_current(generation)) return;
      }
      if (repository is PortalBookingRepository) {
        try {
          all = await (repository as PortalBookingRepository).refreshBookings(
            owner,
          );
        } catch (_) {
          /* Retain local status and pending fix on connection loss. */
        }
      }
      if (!_current(generation)) return;
      _loadBookings(all);
      notifyListeners();
      for (final b in bookings.values.toList()) {
        if (!_current(generation)) return;
        final state = _sessions.putIfAbsent(
          b.id,
          () => _GpsSession.fromBooking(b),
        );
        if (b.trackingTerminated ||
            b.isHistory ||
            b.status == BookingStatus.inProgress) {
          state.terminated = true;
          state.terminationPending = false;
        }
        final transmitted = b.locationTransmittedAt;
        if (!state.terminated &&
            transmitted != null &&
            b.workshopId != null &&
            b.locationRecordedAt != null &&
            EmergencyRouting.validCoordinates(b.latitude, b.longitude) &&
            (state.workshop == b.workshopId ||
                state.latest?.at == b.locationRecordedAt) &&
            (state.sentAt == null || transmitted.isAfter(state.sentAt!))) {
          state.sent = _GpsFix(
            b.latitude!,
            b.longitude!,
            b.locationRecordedAt!,
          );
          state.sentAt = transmitted;
          state.workshop = b.workshopId;
        }
        _detectArrival(b, state);
        await _save(owner, b.id, state);
        if (!_current(generation)) return;
        if (!b.activeEmergency) continue;
        try {
          if (state.terminated) {
            if (state.terminationPending && !b.trackingTerminated) {
              bookings[b.id] = await (repository as EmergencyJourneyRepository)
                  .updateEmergencyJourney(owner, b, trackingTerminated: true);
              if (!_current(generation)) return;
              state.terminationPending = false;
              await _save(owner, b.id, state);
            }
            continue;
          }
          final latest = state.latest;
          if (!b.locationConsent || b.workshopId == null || latest == null) {
            continue;
          }
          // A queued initial fix is sent once even with automatic updates off.
          final first = state.sentAt == null || state.workshop != b.workshopId;
          if (!first && !automaticUpdates) continue;
          final displacement = state.sent == null
              ? 100.0
              : Geolocator.distanceBetween(
                  state.sent!.lat,
                  state.sent!.lon,
                  latest.lat,
                  latest.lon,
                );
          if (!first &&
              !state.pending &&
              _now().difference(state.sentAt!) <
                  transmissionInterval(displacement)) {
            continue;
          }
          if (!first && state.sent?.at == latest.at) continue;
          DateTime? eta;
          if (b.status == BookingStatus.approved) {
            try {
              eta = _now().add(
                await _routing.travelTime(
                  latest.lat,
                  latest.lon,
                  b.workshopLatitude,
                  b.workshopLongitude,
                ),
              );
            } on JourneyException catch (error) {
              messages[b.id] = error.message;
            }
          }
          if (!_current(generation) || !first && !automaticUpdates) continue;
          final updated = await (repository as EmergencyJourneyRepository)
              .updateEmergencyJourney(
                owner,
                b.copyWith(
                  latitude: latest.lat,
                  longitude: latest.lon,
                  locationRecordedAt: latest.at,
                ),
                eta: eta,
              );
          if (!_current(generation)) return;
          bookings[b.id] = updated;
          state.sent =
              EmergencyRouting.validCoordinates(
                    updated.latitude,
                    updated.longitude,
                  ) &&
                  updated.locationRecordedAt != null
              ? _GpsFix(
                  updated.latitude!,
                  updated.longitude!,
                  updated.locationRecordedAt!,
                )
              : latest;
          state.sentAt = _now();
          state.pending = false;
          state.workshop = b.workshopId;
          if (updated.trackingTerminated) state.terminated = true;
          messages.remove(b.id);
          await _save(owner, b.id, state);
        } catch (_) {
          if (!_current(generation)) return;
          state.pending = true;
          await _save(owner, b.id, state);
          messages[b.id] = 'Latest GPS location is saved on this device and will retry when the assigned workshop is reachable.';
        }
      }
      _syncPositionStream(generation);
    } catch (_) {
      // The next minute retries local storage/session or network failures.
    } finally {
      _refreshing = false;
      done.complete();
      if (!_disposed) notifyListeners();
      if (_refreshAgain || _owner != owner) {
        _refreshAgain = false;
        if (!_disposed) unawaited(refresh());
      }
    }
  }

  void _loadBookings(List<Booking> all) {
    bookings
      ..clear()
      ..addEntries(
        all
            .where((b) => b.emergency && b.remoteId != null)
            .map((b) => MapEntry(b.id, b)),
      );
  }

  void _detectArrival(Booking b, _GpsSession state) {
    final fix = state.latest;
    if (state.terminated ||
        fix == null ||
        b.workshopId == null ||
        !EmergencyRouting.validCoordinates(
          b.workshopLatitude,
          b.workshopLongitude,
        )) {
      return;
    }
    if (Geolocator.distanceBetween(
          fix.lat,
          fix.lon,
          b.workshopLatitude!,
          b.workshopLongitude!,
        ) <=
        10) {
      state.terminated = true;
      state.terminationPending = true;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _timer?.cancel();
    unawaited(_positionSubscription?.cancel());
    _routing.close();
    super.dispose();
  }
}

class _GpsFix {
  const _GpsFix(this.lat, this.lon, this.at);
  final double lat, lon;
  final DateTime at;
  Map<String, Object?> toJson() => {
    'lat': lat,
    'lon': lon,
    'at': at.toIso8601String(),
  };
  static _GpsFix? fromJson(Object? value) {
    if (value is! Map) return null;
    return _GpsFix(
      (value['lat'] as num).toDouble(),
      (value['lon'] as num).toDouble(),
      DateTime.parse(value['at'] as String),
    );
  }
}

class _GpsSession {
  _GpsFix? latest, sent;
  DateTime? sentAt;
  String? workshop;
  bool terminated = false, terminationPending = false, pending = false;
  _GpsSession();
  factory _GpsSession.fromBooking(Booking b) {
    final state = _GpsSession();
    if (b.locationConsent &&
        EmergencyRouting.validCoordinates(b.latitude, b.longitude) &&
        b.locationRecordedAt != null) {
      state.latest = _GpsFix(b.latitude!, b.longitude!, b.locationRecordedAt!);
      if (b.workshopId != null) {
        state.sent = state.latest;
        state.sentAt = b.locationTransmittedAt ?? b.locationRecordedAt;
        state.workshop = b.workshopId;
      }
    }
    state.terminated = b.trackingTerminated || b.isHistory;
    return state;
  }
  factory _GpsSession.fromJson(Map<String, Object?> json) => _GpsSession()
    ..latest = _GpsFix.fromJson(json['latest'])
    ..sent = _GpsFix.fromJson(json['sent'])
    ..sentAt = DateTime.tryParse(json['sentAt'] as String? ?? '')
    ..workshop = json['workshop'] as String?
    ..terminated = json['terminated'] == true
    ..terminationPending = json['terminationPending'] == true
    ..pending = json['pending'] == true;
  Map<String, Object?> toJson() => {
    'latest': latest?.toJson(),
    'sent': sent?.toJson(),
    'sentAt': sentAt?.toIso8601String(),
    'workshop': workshop,
    'terminated': terminated,
    'terminationPending': terminationPending,
    'pending': pending,
  };
}

class JourneyException implements Exception {
  const JourneyException(this.message);
  final String message;
  @override
  String toString() => message;
}

class EmergencyRouting {
  final _client = http.Client();
  static bool validCoordinates(double? lat, double? lon) =>
      lat != null &&
      lon != null &&
      lat.isFinite &&
      lon.isFinite &&
      lat.abs() <= 90 &&
      lon.abs() <= 180;

  static Future<void> requestLocationPermission() async {
    if (await Geolocator.checkPermission() == LocationPermission.denied) {
      await Geolocator.requestPermission();
    }
  }

  static Stream<Position> backgroundPositions() {
    final LocationSettings settings;
    if (defaultTargetPlatform == TargetPlatform.android) {
      settings = AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
        intervalDuration: const Duration(minutes: 1),
        foregroundNotificationConfig: ForegroundNotificationConfig(
          notificationTitle: CarCareLocale.text('Emergency GPS sharing'),
          notificationText: CarCareLocale.text('Sharing location with your assigned workshop'),
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      settings = AppleSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: 0,
        pauseLocationUpdatesAutomatically: false,
        showBackgroundLocationIndicator: true,
        allowBackgroundLocationUpdates: true,
      );
    } else {
      settings = const LocationSettings(accuracy: LocationAccuracy.high);
    }
    return Geolocator.getPositionStream(locationSettings: settings);
  }

  static Future<Position> currentPosition({
    bool requestPermission = false,
  }) async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw const JourneyException(
        'Location services are off. Enable them to update arrival automatically.',
      );
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied && requestPermission) {
      permission = await Geolocator.requestPermission();
    }
    if (permission != LocationPermission.always &&
        permission != LocationPermission.whileInUse) {
      throw const JourneyException(
        'Location permission is unavailable. Enable it in device settings and retry. Arrival remains unavailable until location access is restored.',
      );
    }
    try {
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 15),
        ),
      );
      if (!validCoordinates(position.latitude, position.longitude) ||
          position.timestamp.isBefore(
            DateTime.now().subtract(const Duration(minutes: 10)),
          ) ||
          position.timestamp.isAfter(
            DateTime.now().add(const Duration(minutes: 1)),
          )) {
        throw const FormatException();
      }
      return position;
    } catch (_) {
      throw const JourneyException(
        'Current location is unavailable. Retry when a GPS fix is available.',
      );
    }
  }

  Future<Duration> travelTime(
    double lat,
    double lon,
    double? destinationLat,
    double? destinationLon,
  ) async {
    if (!validCoordinates(lat, lon) ||
        !validCoordinates(destinationLat, destinationLon)) {
      throw const JourneyException(
        'Workshop coordinates are unavailable. Contact the workshop for its location; automatic arrival will retry.',
      );
    }
    try {
      final uri = Uri.https(
        'router.project-osrm.org',
        '/route/v1/driving/$lon,$lat;$destinationLon,$destinationLat',
        {'overview': 'false', 'alternatives': 'false', 'steps': 'false'},
      );
      final response = await _client
          .get(uri)
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) throw const FormatException();
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final routes = data['routes'] as List?;
      if (data['code'] != 'Ok' || routes == null || routes.isEmpty) {
        throw const FormatException();
      }
      final seconds = (routes.first['duration'] as num).toDouble();
      if (!seconds.isFinite || seconds < 0 || seconds > 7 * 86400) {
        throw const FormatException();
      }
      return Duration(seconds: math.max(60, seconds.ceil()));
    } catch (_) {
      throw const JourneyException(
        'Routing is unavailable. Your last saved arrival estimate is retained, if available; automatic updates will retry.',
      );
    }
  }

  void close() => _client.close();
}

abstract final class WorkshopNavigation {
  static const _channel = MethodChannel('carcare/navigation');
  static Future<bool> open(Booking booking, String app) async {
    if (!EmergencyRouting.validCoordinates(
      booking.workshopLatitude,
      booking.workshopLongitude,
    )) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('navigate', {
            'app': app,
            'latitude': booking.workshopLatitude,
            'longitude': booking.workshopLongitude,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
