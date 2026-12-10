import 'dart:async';
import '../l10n/locale_controller.dart';

import 'package:flutter/foundation.dart';

import '../core/connectivity/internet_monitor.dart';
import '../core/notifications/notification_gateway.dart';
import '../core/storage/local_database.dart';
import '../core/storage/record_store.dart';
import '../core/storage/supabase_record_store.dart';
import '../features/auth/auth_repository.dart';
import '../features/auth/supabase_account_api.dart';
import '../features/auth/supabase_account_cache.dart';
import '../features/auth/supabase_auth_repository.dart';
import '../features/bookings/bookings.dart';
import '../features/bookings/emergency_journey.dart';
import '../features/bookings/supabase_booking_repository.dart';
import '../features/bookings/supabase_workshop_directory.dart';
import '../features/auth/remote_account_session.dart';
import '../features/diagnostics/diagnostics_monitor.dart';
import '../features/diagnostics/fault_notifications.dart';
import '../features/diagnostics/telemetry_repository.dart';
import '../features/diagnostics/dtc_catalog.dart';
import '../features/health/health_model.dart';
import '../features/health/qwen_health_model.dart';
import '../features/health/qwen_runtime.dart';
import '../features/health/ollama_runtime.dart';
import '../features/health/chat_repository.dart';
import '../features/health/vehicle_context.dart';
import '../features/health/vehicle_health_assistant.dart';
import '../features/maintenance/maintenance.dart';
import '../features/maintenance/derived_maintenance.dart';
import '../features/settings/notifications.dart';
import '../features/settings/preferences.dart';
import '../features/vehicles/vehicles.dart';
import '../models/vehicle_protocol_catalog.dart';

/// Composition root. Features depend on injectable repositories rather than
/// platform singletons; connectivity never gates local functionality.
class AppController extends ChangeNotifier {
  AppController({
    required this.database,
    required RecordStore store,
    required this.auth,
    required this.internet,
    required this.deviceNotifications,
    DiagnosticsMonitor? monitor,
    HealthModel? healthModel,
    BookingRepository? bookingRepository,
    this.workshopDirectory,
  }) {
    this.store = auth is RemoteAccountSession
        ? SupabaseRecordStore(
            local: store,
            session: auth as RemoteAccountSession,
          )
        : store;
    final featureStore = this.store;
    cloudSync?.addListener(_changed);
    cloudSync?.onSynchronized = () async {
      if (!_disposed && !_endingSession && user != null) {
        await diagnostics.reloadStoredOdometer();
        await refresh();
      }
    };
    vehicles = LocalVehicleRepository(featureStore);
    maintenance = LocalMaintenanceRepository(featureStore);
    bookings =
        bookingRepository ??
        (auth is RemoteAccountSession
            ? SupabaseBookingRepository(
                store: featureStore,
                session: auth as RemoteAccountSession,
                directory:
                    workshopDirectory ?? const UnavailableWorkshopDirectory(),
              )
            : LocalBookingRepository(featureStore));
    emergencyJourneys = EmergencyJourneyController(bookings, store);
    preferences = LocalPreferencesRepository(featureStore);
    notificationRepository = LocalNotificationRepository(featureStore);
    telemetry = TelemetryRepository(featureStore);
    health = HealthRepository(
      telemetry,
      model: healthModel ?? QwenHealthModel(runtime: configuredQwenRuntime()),
    );
    assistant = VehicleHealthAssistant(
      contexts: VehicleContextBuilder(
        vehicles: vehicles,
        telemetry: telemetry,
        maintenance: maintenance,
      ),
      chats: HealthChatRepository(featureStore, vehicles),
      model: health.model,
    );
    diagnostics =
        monitor ??
        DiagnosticsMonitor(telemetry: telemetry, onAlert: notifyLocal);
    cloudSync?.canSync = () => !diagnostics.backgroundStorageInUse;
    diagnostics.beforeBackgroundStart = () async {
      await cloudSync?.settled;
    };
    diagnostics.addListener(_diagnosticsChanged);
    _lastInternetOnline = internet.online;
    internet.addListener(_internetChanged);
    final availability = auth;
    if (availability is AccountServiceAvailability) {
      _availabilitySubscription = (availability as AccountServiceAvailability)
          .onAvailabilityChanged
          .listen((_) => _changed());
    }
    final sessionLifecycle = auth;
    if (sessionLifecycle is AccountSessionLifecycle) {
      _authSubscription = (sessionLifecycle as AccountSessionLifecycle)
          .onSessionInvalidated
          .listen((_) {
            unawaited(_sessionInvalidated());
          });
    }
  }
  factory AppController.supabase({SupabaseAccountConfig? config}) {
    final settings = config ?? SupabaseAccountConfig.fromEnvironment();
    final database = LocalDatabase();
    final internet = InternetMonitor();
    return AppController(
      database: database,
      store: SqliteRecordStore(database),
      auth: SupabaseAuthRepository(
        api: HttpSupabaseAccountApi(settings),
        cache: SupabaseAccountCache(database),
        isOnline: () => internet.online != false,
      ),
      internet: internet,
      deviceNotifications: NotificationGateway(),
      workshopDirectory: SupabaseWorkshopDirectory(settings),
    );
  }
  factory AppController.local() {
    final database = LocalDatabase();
    return AppController(
      database: database,
      store: SqliteRecordStore(database),
      auth: LocalAuthRepository(database),
      internet: InternetMonitor(),
      deviceNotifications: NotificationGateway(),
    );
  }
  final LocalDatabase database;
  late final RecordStore store;
  SupabaseRecordStore? get cloudSync =>
      store is SupabaseRecordStore ? store as SupabaseRecordStore : null;
  final AuthRepository auth;
  final InternetMonitor internet;
  final NotificationGateway deviceNotifications;
  final WorkshopDirectory? workshopDirectory;
  late final LocalVehicleRepository vehicles;
  late final LocalMaintenanceRepository maintenance;
  late final BookingRepository bookings;
  late final EmergencyJourneyController emergencyJourneys;
  late final LocalPreferencesRepository preferences;
  late final LocalNotificationRepository notificationRepository;
  late final TelemetryRepository telemetry;
  late final HealthRepository health;
  late final VehicleHealthAssistant assistant;
  late final DiagnosticsMonitor diagnostics;
  AppPreferences prefs = const AppPreferences();
  List<Vehicle> vehicleList = [];
  List<MaintenanceInterval> intervals = [];
  List<DerivedMaintenanceItem> derivedMaintenance = [];
  List<AppNotification> notifications = [];
  Vehicle? selectedVehicle;
  Timer? _maintenanceTimer;
  StreamSubscription<void>? _authSubscription;
  StreamSubscription<void>? _availabilitySubscription;
  bool? _lastInternetOnline;
  bool _disposed = false;
  int _generation = 0;
  int _refreshRequest = 0;
  bool _endingSession = false;
  bool _loadingWorkspace = false;
  bool get workspaceReady => !_loadingWorkspace && !_endingSession;
  Future<void> _refreshTail = Future<void>.value();
  int _lastOdometerVersion = -1;
  bool _backgroundWasActive = false;
  Account? get user => auth.currentUser;
  bool get offlineMode =>
      internet.online == false ||
      (auth is AccountServiceAvailability &&
          (auth as AccountServiceAvailability).isOffline);

  /// Local features always have a durable workspace, including when signed out.
  int get ownerId => user?.id ?? LocalDatabase.guestOwnerId;

  void _internetChanged() {
    if (_disposed) return;
    final recovered = internet.online == true && _lastInternetOnline != true;
    _lastInternetOnline = internet.online;
    if (recovered && user != null && !_endingSession) {
      unawaited(emergencyJourneys.refresh());
    }
    _changed();
    final availability = auth;
    if (recovered &&
        user != null &&
        !_endingSession &&
        availability is AccountServiceAvailability) {
      unawaited(
        (availability as AccountServiceAvailability)
            .revalidateSession()
            .then((_) => syncCloud())
            .catchError((Object _) {
              // Account outages leave local features available. A definite
              // rejection closes the identity through the session lifecycle.
            }),
      );
    }
  }

  Future<Map<String, Object?>> captureBookingDiagnostics(
    int owner,
    String vehicleId,
  ) async {
    if (user?.id != owner) throw StateError('Your account session changed.');
    final now = DateTime.now().toUtc();
    final samples = <Map<String, Object?>>[];
    final scanner = diagnostics.controller;
    if (diagnostics.boundOwnerId == owner &&
        diagnostics.boundVehicleId == vehicleId &&
        scanner.bluetoothConnected &&
        scanner.ecuVerified) {
      for (final entry in {
        'rpm': scanner.rpm,
        'speed': scanner.speed,
        'fuel': scanner.fuel,
        for (final sample in scanner.ems700Readings.entries)
          'ems700:${sample.key.toRadixString(16)}': sample.value,
      }.entries) {
        final r = entry.value;
        if (r?.value != null &&
            r!.value!.isFinite &&
            r.error == null &&
            r.failure == null &&
            !r.unsupported &&
            !r.supportUnknown &&
            !r.timestamp.isAfter(now) &&
            now.difference(r.timestamp) <= const Duration(seconds: 30)) {
          samples.add({
            'metric': entry.key,
            'value': r.value,
            'unit': r.unit,
            'timestamp': r.timestamp.toUtc().toIso8601String(),
          });
        }
      }
    }
    FaultSnapshot? faults;
    try {
      faults = await telemetry.latestFaults(owner, vehicleId);
    } catch (_) {
      // Diagnostics are optional: an unavailable local scan must not prevent
      // booking. Still enforce the account and vehicle boundary below.
    }
    if (user?.id != owner || selectedVehicle?.id != vehicleId) {
      throw StateError('The selected account or vehicle changed.');
    }
    final freshFaults =
        faults != null &&
        !faults.timestamp.isAfter(now) &&
        now.difference(faults.timestamp) <= const Duration(seconds: 60);
    return {
      'dtcCodes': freshFaults
          ? faults.codes
                .where(
                  (code) =>
                      code != 'P0000' &&
                      RegExp(r'^[PCBU][0-3][0-9A-F]{3}$').hasMatch(code),
                )
                .toSet()
                .toList()
          : <String>[],
      'telemetrySnapshot': {
        'capturedAt': now.toIso8601String(),
        'faultRecordedAt': freshFaults
            ? faults.timestamp.toUtc().toIso8601String()
            : null,
        'samples': samples,
        'source': samples.isEmpty ? 'unavailable' : 'live_ecu',
        'freshness':
            'Only valid live PID readings at most 30 seconds old are attached.',
      },
    };
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void _diagnosticsChanged() {
    final active = diagnostics.backgroundStorageInUse;
    if (_backgroundWasActive && !active && !_endingSession && user != null) {
      unawaited(syncCloud().catchError((Object _) {}));
    }
    _backgroundWasActive = active;
    if (_lastOdometerVersion != diagnostics.odometerVersion) {
      _lastOdometerVersion = diagnostics.odometerVersion;
      final vehicle = diagnostics.odometerVehicle;
      if (vehicle != null && vehicle.ownerId == ownerId && !_endingSession) {
        vehicleList = [
          for (final item in vehicleList) _withCurrentOdometer(item),
        ];
        if (selectedVehicle?.id == vehicle.id) {
          selectedVehicle = _withCurrentOdometer(selectedVehicle!);
        }
      }
    }
    _changed();
  }

  Vehicle _withCurrentOdometer(Vehicle vehicle) {
    final latest = diagnostics.odometerVehicle;
    if (latest == null ||
        latest.id != vehicle.id ||
        latest.ownerId != vehicle.ownerId ||
        latest.odometerRevision < vehicle.odometerRevision ||
        latest.odometerRevision == vehicle.odometerRevision &&
            latest.estimatedOdometerKm < vehicle.estimatedOdometerKm) {
      return vehicle;
    }
    return Vehicle.fromJson(
      vehicle
          .copyWith(
            mileage: latest.mileage,
            mileageFractionKm: latest.mileageFractionKm,
            mileageEstimated: latest.mileageEstimated,
            odometerRevision: latest.odometerRevision,
          )
          .toJson(),
    );
  }

  Future<void> saveVehicle(
    Vehicle vehicle, {
    int? odometerCorrection,
    bool resumeMonitoring = true,
  }) async {
    if (_endingSession || vehicle.ownerId != ownerId) {
      throw StateError('The vehicle workspace changed. Reopen the vehicle.');
    }
    await _writeVehicle((owner) async {
      await diagnostics.saveVehicleRecord(
        owner,
        vehicle,
        odometerCorrection: odometerCorrection,
        resumeMonitoring: resumeMonitoring,
      );
    });
  }

  Future<void> correctOdometer(Vehicle vehicle, int mileage) async {
    if (_endingSession || vehicle.ownerId != ownerId) {
      throw StateError('The vehicle workspace changed. Reopen the vehicle.');
    }
    if (mileage < 0) throw ArgumentError('Mileage cannot be negative.');
    await _writeVehicle((owner) async {
      await diagnostics.correctOdometer(owner, vehicle.id, mileage);
    });
  }

  Future<void> _writeVehicle(Future<void> Function(int owner) write) async {
    final owner = ownerId;
    final generation = _generation;
    _refreshRequest++;
    final operation = _refreshTail.then((_) async {
      if (_disposed ||
          ownerId != owner ||
          generation != _generation ||
          _endingSession) {
        throw StateError('Your account session changed.');
      }
      await write(owner);
    });
    _refreshTail = operation.catchError((Object _) {});
    await operation;
    if (ownerId == owner && !_endingSession) await refresh();
  }

  Future<void> initialize() async {
    await CarCareLocale.initialize();
    final devicePrefs = await preferences.load(LocalDatabase.guestOwnerId);
    prefs = devicePrefs;
    CarCareLocale.set(prefs.language);
    await DtcCatalog.load();
    await database.database;
    await deviceNotifications.initialize();
    // No remembered identity means a previous service may not retain access.
    await diagnostics.unbind();
    await internet.start();
    if (_disposed) return;
    await auth.restoreSession();
    if (_disposed) return;
    await signedIn();
    _maintenanceTimer?.cancel();
    _maintenanceTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      unawaited(refresh().catchError((Object _) {}));
      unawaited(syncCloud().catchError((Object _) {}));
    });
    _changed();
  }

  Future<void> signedIn() async {
    final owner = ownerId;
    if (_endingSession || _disposed) return;
    _loadingWorkspace = true;
    try {
      if (selectedVehicle?.ownerId != owner ||
          diagnostics.boundOwnerId != null &&
              diagnostics.boundOwnerId != owner) {
        _generation++;
        _refreshRequest++;
        _clear();
        await _refreshTail;
        await _unloadAi();
        await diagnostics.unbind();
      }
      final generation = ++_generation;
      var loaded = await preferences.load(owner);
      if (loaded.language == 'system') {
        final devicePrefs = await preferences.load(LocalDatabase.guestOwnerId);
        loaded = loaded.copyWith(language: devicePrefs.language);
      }
      if (ownerId != owner || generation != _generation || _endingSession) {
        return;
      }
      prefs = loaded;
      CarCareLocale.set(prefs.language);
      emergencyJourneys.setAutomaticUpdates(loaded.automaticGpsUpdates);
      await refresh();
      unawaited(syncCloud().catchError((Object _) {}));
    } finally {
      _loadingWorkspace = false;
      _changed();
    }
  }

  Future<void> syncCloud() async {
    final owner = user?.id;
    if (owner == null ||
        _endingSession ||
        _disposed ||
        internet.online == false) {
      return;
    }
    await cloudSync?.synchronize(owner);
  }

  Future<void> refresh() async {
    if (_endingSession || _disposed) return;
    final owner = ownerId;
    final generation = _generation;
    final request = ++_refreshRequest;
    final vehicleId = selectedVehicle?.id;
    final operation = _refreshTail.then(
      (_) => _refresh(owner, vehicleId, generation, request),
    );
    // Keep the queue usable after a failed read while propagating to this caller.
    _refreshTail = operation.catchError((Object _) {});
    await operation;
    // A mutation awaiting refresh must also wait for a newer coalesced request.
    while (!_disposed && !_endingSession && ownerId == owner) {
      final pending = _refreshTail;
      await pending;
      if (identical(pending, _refreshTail)) break;
    }
  }

  Future<void> _refresh(
    int owner,
    String? vehicleId,
    int generation,
    int request,
  ) async {
    bool current() =>
        !_disposed &&
        !_endingSession &&
        ownerId == owner &&
        generation == _generation &&
        request == _refreshRequest;
    if (!current()) return;
    final list = await vehicles.list(owner);
    if (!current()) return;
    final preferredBackground =
        vehicleId == null ||
            diagnostics.boundOwnerId != owner ||
            diagnostics.boundVehicleId != vehicleId
        ? await diagnostics.preferredBackgroundVehicle(owner, list)
        : null;
    if (!current()) return;
    final choices = list.where((vehicle) => vehicle.id == vehicleId);
    final vehicle =
        choices.firstOrNull ?? preferredBackground ?? list.firstOrNull;
    var currentIntervals = <MaintenanceInterval>[];
    var derivedItems = <DerivedMaintenanceItem>[];
    if (vehicle != null) {
      final newBinding =
          diagnostics.boundOwnerId != owner ||
          diagnostics.boundVehicleId != vehicle.id;
      await diagnostics.bind(
        ownerId: owner,
        vehicleId: vehicle.id,
        scannerAddress: vehicle.scannerAddress,
        scannerName: vehicle.scannerName,
      );
      if (!current()) return;
      final scanner = diagnostics.controller;
      final protocol = VehicleProtocolCatalog.selectionForId(vehicle.protocolId);
      if ((newBinding ||
              (!scanner.bluetoothConnected &&
                  !scanner.busy &&
                  !diagnostics.backgroundEnabled)) &&
          scanner.selectedProtocolOption?.id != protocol.id) {
        await scanner.selectProtocolOption(protocol, reconnect: false);
      }
      if (!current()) return;
      currentIntervals = await maintenance.list(owner, vehicle.id);
      if (!current()) return;
      derivedItems = DerivedMaintenanceItem.fromRecordedData(
        samples: await telemetry.samples(owner, vehicle.id),
        faults: await telemetry.latestFaults(owner, vehicle.id),
        history: await maintenance.history(owner, vehicle.id),
      );
      if (!current()) return;
      final reminders = await notificationRepository.checkMaintenance(
        owner,
        vehicle,
        currentIntervals,
      );
      if (!current()) return;
      if (prefs.notifications) {
        for (final item in reminders) {
          if (!current()) return;
          await deviceNotifications.show(item.displayTitle, item.displayBody);
        }
      }
    } else {
      await diagnostics.unbind();
    }
    if (!current()) return;
    final currentNotifications = await notificationRepository.list(owner);
    if (!current()) return;
    // Publish one coherent snapshot, never half of an obsolete refresh.
    vehicleList = list.map(_withCurrentOdometer).toList();
    selectedVehicle = vehicle == null ? null : _withCurrentOdometer(vehicle);
    intervals = currentIntervals;
    derivedMaintenance = derivedItems;
    notifications = currentNotifications;
    if (preferredBackground != null && vehicle?.id == preferredBackground.id) {
      unawaited(diagnostics.restoreBackground());
    } else {
      diagnostics.autoConnectSaved();
    }
    _changed();
  }

  Future<void> _unloadAi() async {
    await assistant.cancel();
    await health.unload();
  }

  Future<void> selectVehicle(String id) async {
    if (_endingSession) return;
    // Invalidate pending answers immediately; cleanup runs on the native worker.
    unawaited(_unloadAi().catchError((Object _) {}));
    if (_endingSession || _disposed) return;
    selectedVehicle = vehicleList.firstWhere((vehicle) => vehicle.id == id);
    intervals = [];
    derivedMaintenance = [];
    _changed();
    await refresh();
  }

  Future<void> deleteVehicle(String id) async {
    if (_endingSession) {
      throw StateError('The vehicle workspace is changing. Please try again.');
    }
    final owner = ownerId;
    final generation = _generation;
    _refreshRequest++;
    final operation = _refreshTail.then((_) async {
      if (ownerId != owner || generation != _generation || _endingSession) {
        throw StateError('Your account session changed.');
      }
      if (diagnostics.boundOwnerId == owner &&
          diagnostics.boundVehicleId == id) {
        await diagnostics.unbind();
      }
      if (ownerId != owner || generation != _generation || _endingSession) {
        throw StateError('Your account session changed.');
      }
      await vehicles.delete(owner, id);
    });
    _refreshTail = operation.catchError((Object _) {});
    await operation;
    await refresh();
  }

  Future<void> savePreferences(AppPreferences value) async {
    if (_endingSession) return;
    final owner = ownerId;
    final generation = _generation;
    await preferences.save(owner, value);
    if (ownerId != owner || generation != _generation || _endingSession) {
      return;
    }
    if (owner != LocalDatabase.guestOwnerId) {
      final devicePrefs = await preferences.load(LocalDatabase.guestOwnerId);
      await preferences.save(LocalDatabase.guestOwnerId,
          devicePrefs.copyWith(language: value.language));
    }
    if (ownerId != owner || generation != _generation || _endingSession) {
      return;
    }
    final enablingGps = !prefs.automaticGpsUpdates && value.automaticGpsUpdates;
    prefs = value;
    CarCareLocale.set(value.language);
    diagnostics.updateLanguage(value.language);
    emergencyJourneys.setAutomaticUpdates(value.automaticGpsUpdates);
    _changed();
    if (enablingGps) {
      unawaited(
        EmergencyRouting.requestLocationPermission()
            .then((_) => emergencyJourneys.refresh())
            .catchError((Object _) {}),
      );
    }
  }

  Future<void> notifyLocal(
    String title,
    String body, {
    bool severe = false,
  }) async {
    if (_endingSession || _disposed) return;
    final owner = ownerId;
    final generation = _generation;
    // The scanner may still be bound to the prior selection during a switch.
    final boundOwner = diagnostics.boundOwnerId;
    if (boundOwner != null && boundOwner != owner) return;
    final vehicleId = diagnostics.boundVehicleId ?? selectedVehicle?.id;
    bool current() =>
        !_disposed &&
        !_endingSession &&
        ownerId == owner &&
        generation == _generation;
    await notificationRepository.add(
      owner,
      AppNotification.create(
        title: title,
        body: body,
        severe: severe,
        vehicleId: vehicleId,
        type: severe ? 'fault' : 'general',
      ),
    );
    if (!current()) return;
    if (prefs.notifications || severe) {
      await FaultNotifications.show(title, body, severe: severe);
    }
    if (!current()) return;
    final currentNotifications = await notificationRepository.list(owner);
    if (!current()) return;
    notifications = currentNotifications;
    _changed();
  }

  Future<void> logout() async {
    if (_endingSession) return;
    _endingSession = true;
    _generation++;
    _refreshRequest++;
    try {
      await _unloadAi();
      await _refreshTail;
      await diagnostics.unbind();
      await auth.logout();
    } finally {
      _endingSession = false;
      if (user == null) {
        _clear();
        await deviceNotifications.plugin.cancelAll().catchError((Object _) {});
        await signedIn();
      } else {
        await refresh().catchError((Object _) {});
      }
    }
  }

  Future<void> _sessionInvalidated() async {
    if (_disposed || _endingSession) return;
    _endingSession = true;
    _generation++;
    _refreshRequest++;
    try {
      await _refreshTail;
      await Future.wait([
        _unloadAi(),
        diagnostics.unbind(),
        deviceNotifications.plugin.cancelAll(),
      ]);
    } catch (_) {
      // The identity boundary still closes if OS notification cleanup fails.
    } finally {
      _endingSession = false;
      if (!_disposed) {
        _clear();
        await signedIn();
      }
    }
  }

  Future<void> deleteAccount() async {
    if (_endingSession) {
      throw const AuthException(
        'An account operation is already in progress. Please wait and try again.',
      );
    }
    _endingSession = true;
    _generation++;
    _refreshRequest++;
    try {
      await _unloadAi();
      await _refreshTail;
      await diagnostics.unbind();
      await auth.deleteAccount();
    } finally {
      _endingSession = false;
      // A failed deletion must leave the existing account coherently bound.
      // Remote deletion may succeed even if device-cache cleanup later throws.
      if (user == null) {
        _clear();
        await deviceNotifications.plugin.cancelAll().catchError((Object _) {});
        await signedIn();
      } else {
        await refresh().catchError((Object _) {});
      }
    }
  }

  void _clear() {
    _generation++;
    vehicleList = [];
    intervals = [];
    derivedMaintenance = [];
    notifications = [];
    selectedVehicle = null;
    prefs = AppPreferences(language: prefs.language);
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    emergencyJourneys.dispose();
    workshopDirectory?.close();
    _maintenanceTimer?.cancel();
    unawaited(_authSubscription?.cancel());
    unawaited(_availabilitySubscription?.cancel());
    final sessionLifecycle = auth;
    final Future<void> authSettled;
    if (sessionLifecycle is AccountSessionLifecycle) {
      final lifecycle = sessionLifecycle as AccountSessionLifecycle;
      lifecycle.dispose();
      authSettled = lifecycle.settledFuture;
    } else {
      authSettled = Future<void>.value();
    }
    unawaited(
      _unloadAi()
          .then((_) async {
            final runtime = assistant.runtime;
            if (runtime is DisposableQwenRuntime) {
              await runtime.dispose();
            }
          })
          .catchError((Object _) {}),
    );
    diagnostics.removeListener(_diagnosticsChanged);
    diagnostics.dispose();
    internet.removeListener(_internetChanged);
    internet.dispose();
    final sync = cloudSync;
    sync?.removeListener(_changed);
    sync?.dispose();
    unawaited(
      Future.wait([authSettled, if (sync != null) sync.settled])
          .then((_) => database.close()),
    );
    super.dispose();
  }
}
