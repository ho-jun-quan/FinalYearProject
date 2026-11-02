import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/connectivity/internet_monitor.dart';
import '../core/notifications/notification_gateway.dart';
import '../core/storage/local_database.dart';
import '../core/storage/record_store.dart';
import '../features/auth/auth_repository.dart';
import '../features/bookings/bookings.dart';
import '../features/diagnostics/diagnostics_monitor.dart';
import '../features/diagnostics/fault_notifications.dart';
import '../features/diagnostics/telemetry_repository.dart';
import '../features/health/health_model.dart';
import '../features/maintenance/maintenance.dart';
import '../features/settings/notifications.dart';
import '../features/settings/preferences.dart';
import '../features/vehicles/vehicles.dart';
import '../models/vehicle_protocol_catalog.dart';

/// Composition root. Features depend on injectable repositories rather than
/// platform singletons; connectivity never gates local functionality.
class AppController extends ChangeNotifier {
  AppController({
    required this.database,
    required this.store,
    required this.auth,
    required this.internet,
    required this.deviceNotifications,
    DiagnosticsMonitor? monitor,
  }) {
    vehicles = LocalVehicleRepository(store);
    maintenance = LocalMaintenanceRepository(store);
    bookings = LocalBookingRepository(store);
    preferences = LocalPreferencesRepository(store);
    notificationRepository = LocalNotificationRepository(store);
    telemetry = TelemetryRepository(store);
    health = HealthRepository(telemetry);
    diagnostics =
        monitor ??
        DiagnosticsMonitor(telemetry: telemetry, onAlert: notifyLocal);
    diagnostics.addListener(_changed);
    internet.addListener(_changed);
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
  final RecordStore store;
  final AuthRepository auth;
  final InternetMonitor internet;
  final NotificationGateway deviceNotifications;
  late final LocalVehicleRepository vehicles;
  late final LocalMaintenanceRepository maintenance;
  late final LocalBookingRepository bookings;
  late final LocalPreferencesRepository preferences;
  late final LocalNotificationRepository notificationRepository;
  late final TelemetryRepository telemetry;
  late final HealthRepository health;
  late final DiagnosticsMonitor diagnostics;
  AppPreferences prefs = const AppPreferences();
  List<Vehicle> vehicleList = [];
  List<MaintenanceInterval> intervals = [];
  List<AppNotification> notifications = [];
  Vehicle? selectedVehicle;
  Timer? _maintenanceTimer;
  bool _disposed = false;
  int _generation = 0;
  int _refreshRequest = 0;
  bool _endingSession = false;
  Future<void> _refreshTail = Future<void>.value();
  Account? get user => auth.currentUser;
  int get ownerId => user!.id;
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> initialize() async {
    await database.database;
    await deviceNotifications.initialize();
    // No remembered identity means a previous service may not retain access.
    await diagnostics.unbind();
    await auth.restoreSession();
    unawaited(internet.start());
    if (user != null) await signedIn();
    _maintenanceTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (user != null) unawaited(refresh().catchError((Object _) {}));
    });
    _changed();
  }

  Future<void> signedIn() async {
    final owner = user?.id;
    if (owner == null || _endingSession) return;
    final generation = ++_generation;
    final loaded = await preferences.load(owner);
    if (user?.id != owner || generation != _generation || _endingSession) {
      return;
    }
    prefs = loaded;
    await refresh();
  }

  Future<void> refresh() async {
    if (user == null || _endingSession || _disposed) return;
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
    while (!_disposed && !_endingSession && user?.id == owner) {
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
        user?.id == owner &&
        generation == _generation &&
        request == _refreshRequest;
    if (!current()) return;
    final list = await vehicles.list(owner);
    if (!current()) return;
    final choices = list.where((vehicle) => vehicle.id == vehicleId);
    final vehicle = choices.firstOrNull ?? list.firstOrNull;
    var currentIntervals = <MaintenanceInterval>[];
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
      final protocolId =
          vehicle.protocolId ?? VehicleProtocolCatalog.defaultOption.id;
      if ((newBinding ||
              (!scanner.bluetoothConnected &&
                  !scanner.busy &&
                  !diagnostics.backgroundEnabled)) &&
          scanner.selectedProtocolOption?.id != protocolId) {
        await diagnostics.restoreProtocol(protocolId);
      }
      if (!current()) return;
      currentIntervals = await maintenance.list(owner, vehicle.id);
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
          await deviceNotifications.show(item.title, item.body);
        }
      }
    } else {
      await diagnostics.unbind();
    }
    if (!current()) return;
    final currentNotifications = await notificationRepository.list(owner);
    if (!current()) return;
    // Publish one coherent snapshot, never half of an obsolete refresh.
    vehicleList = list;
    selectedVehicle = vehicle;
    intervals = currentIntervals;
    notifications = currentNotifications;
    _changed();
  }

  Future<void> selectVehicle(String id) async {
    if (_endingSession || user == null) return;
    selectedVehicle = vehicleList.firstWhere((vehicle) => vehicle.id == id);
    intervals = [];
    _changed();
    await refresh();
  }

  Future<void> deleteVehicle(String id) async {
    if (user == null || _endingSession) {
      throw StateError('Sign in before changing vehicles.');
    }
    final owner = ownerId;
    final generation = _generation;
    _refreshRequest++;
    final operation = _refreshTail.then((_) async {
      if (user?.id != owner || generation != _generation || _endingSession) {
        throw StateError('Your account session changed.');
      }
      if (diagnostics.boundOwnerId == owner &&
          diagnostics.boundVehicleId == id) {
        await diagnostics.unbind();
      }
      if (user?.id != owner || generation != _generation || _endingSession) {
        throw StateError('Your account session changed.');
      }
      await vehicles.delete(owner, id);
    });
    _refreshTail = operation.catchError((Object _) {});
    await operation;
    await refresh();
  }

  Future<void> savePreferences(AppPreferences value) async {
    if (user == null || _endingSession) return;
    final owner = ownerId;
    final generation = _generation;
    await preferences.save(owner, value);
    if (user?.id != owner || generation != _generation || _endingSession) {
      return;
    }
    prefs = value;
    _changed();
  }

  Future<void> notifyLocal(
    String title,
    String body, {
    bool severe = false,
  }) async {
    if (user == null || _endingSession || _disposed) return;
    final owner = ownerId;
    final generation = _generation;
    // The scanner may still be bound to the prior selection during a switch.
    final boundOwner = diagnostics.boundOwnerId;
    if (boundOwner != null && boundOwner != owner) return;
    final vehicleId = diagnostics.boundVehicleId ?? selectedVehicle?.id;
    bool current() =>
        !_disposed &&
        !_endingSession &&
        user?.id == owner &&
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
      await _refreshTail;
      await diagnostics.unbind();
      await auth.logout();
      _clear();
      await deviceNotifications.plugin.cancelAll();
    } finally {
      _endingSession = false;
      if (user != null) await refresh().catchError((Object _) {});
    }
  }

  Future<void> deleteAccount(String password) async {
    if (_endingSession) return;
    _endingSession = true;
    _generation++;
    _refreshRequest++;
    try {
      await _refreshTail;
      await diagnostics.unbind();
      await auth.deleteAccount(password);
      _clear();
      await deviceNotifications.plugin.cancelAll();
    } finally {
      _endingSession = false;
      // A wrong password must leave the existing account coherently bound.
      if (user != null) await refresh().catchError((Object _) {});
    }
  }

  void _clear() {
    _generation++;
    vehicleList = [];
    intervals = [];
    notifications = [];
    selectedVehicle = null;
    prefs = const AppPreferences();
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _maintenanceTimer?.cancel();
    diagnostics.removeListener(_changed);
    diagnostics.dispose();
    internet.removeListener(_changed);
    internet.dispose();
    unawaited(database.close());
    super.dispose();
  }
}
