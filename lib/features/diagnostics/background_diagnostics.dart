import 'dart:async';
import 'dart:convert';

import '../../l10n/locale_controller.dart';
import '../../l10n/diagnostic_localization.dart';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../../core/storage/local_database.dart';
import '../../core/storage/record_store.dart';
import '../settings/notifications.dart';
import '../settings/preferences.dart';
import 'diagnostics_monitor.dart';
import 'dtc_catalog.dart';
import 'fault_notifications.dart';
import 'telemetry_repository.dart';

@pragma('vm:entry-point')
void startCarCareDiagnostics() =>
    FlutterForegroundTask.setTaskHandler(CarCareDiagnosticsTask());

/// A dedicated Flutter engine owns the actual RFCOMM connection while Android
/// keeps the connectedDevice foreground service visible. No Activity timer is
/// relied upon after the user explicitly enables monitoring.
class CarCareDiagnosticsTask extends TaskHandler {
  LocalDatabase? _database;
  DiagnosticsMonitor? _monitor;
  int? _ownerId;
  String? _vehicleId;
  String? _runId;
  DateTime _lastSent = DateTime.fromMillisecondsSinceEpoch(0);
  Map<String, Object?>? _lastSnapshot;
  Future<void>? _startup;
  late final _binding = _loadBinding();
  Future<void>? _shutdownFuture;
  bool _stopping = false;
  Map<String, int> _servicePresented = {};

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    try {
      final startup = _startup = _start();
      await startup;
    } catch (failure) {
      _sendStopped(error: 'Background monitoring failed: $failure');
      try {
        await _shutdown();
      } finally {
        await FlutterForegroundTask.stopService();
      }
    }
  }

  Future<Map<String, dynamic>?> _loadBinding() async {
    final encoded = await FlutterForegroundTask.getData<String>(
      key: DiagnosticsMonitor.bindingKey,
    );
    return encoded == null ? null : jsonDecode(encoded) as Map<String, dynamic>;
  }

  Future<void> _start() async {
    final binding = await _binding;
    if (binding == null ||
        binding['ownerId'] is! int ||
        binding['vehicleId'] is! String) {
      throw StateError('No authenticated vehicle binding is saved.');
    }
    final ownerId = _ownerId = binding['ownerId'] as int;
    final vehicleId = _vehicleId = binding['vehicleId'] as String;
    _runId = binding['runId'] as String?;
    if (_stopping) return;
    // Android sqflite shares single-instance handles across Flutter engines.
    // Closing this worker must not invalidate the UI engine's handle.
    final database = _database = LocalDatabase(singleInstance: false);
    final store = SqliteRecordStore(database);
    final initialPreferences = await LocalPreferencesRepository(store)
        .load(ownerId);
    CarCareLocale.set(initialPreferences.language);
    await DtcCatalog.load();
    final monitor = _monitor = DiagnosticsMonitor(
      telemetry: TelemetryRepository(store),
      backgroundWorker: true,
      onAlert: (title, body, {bool severe = false}) async {
        await LocalNotificationRepository(store).add(
          ownerId,
          AppNotification.create(
            title: title,
            body: body,
            vehicleId: vehicleId,
            severe: severe,
            type: 'fault',
          ),
        );
        final preferences = await LocalPreferencesRepository(store)
            .load(ownerId);
        CarCareLocale.set(preferences.language);
        if (severe || preferences.notifications) {
          await FaultNotifications.show(title, body, severe: severe);
        }
      },
    );
    monitor.addListener(_send);
    await monitor.bind(
      ownerId: ownerId,
      vehicleId: vehicleId,
      scannerAddress: binding['scannerAddress'] as String?,
      scannerName: binding['scannerName'] as String?,
    );
    if (_stopping) return;
    await monitor.restoreProtocol(binding['protocolId'] as String?);
    if (_stopping) return;
    await monitor.connectSaved();
    if (_stopping) return;
    _send(force: true);
  }

  void _send({bool force = false}) {
    final monitor = _monitor;
    if (monitor == null || _stopping) return;
    final now = DateTime.now();
    final snapshot = monitor.backgroundSnapshot();
    const importantKeys = [
      'state',
      'ready',
      'connected',
      'busy',
      'error',
      'severe',
    ];
    final changed =
        _lastSnapshot == null ||
        importantKeys.any((key) => _lastSnapshot![key] != snapshot[key]);
    if (!force && !changed && now.difference(_lastSent).inMilliseconds < 1000) {
      return;
    }
    _lastSent = now;
    _lastSnapshot = snapshot;
    FlutterForegroundTask.sendDataToMain({...snapshot, 'runId': _runId});
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    if (_stopping) return;
    _send(force: true);
    final monitor = _monitor;
    if (monitor != null) {
      unawaited(_updateServiceNotification(monitor));
    }
  }

  @override
  void onReceiveData(Object data) {
    if (data is! Map) return;
    if (data['action'] == 'locale' && data['language'] is String) {
      CarCareLocale.set(data['language'] as String);
      final monitor = _monitor;
      if (monitor != null) unawaited(_updateServiceNotification(monitor));
      return;
    }
    if (data['action'] == 'shutdown' && data['token'] is String) {
      unawaited(_acknowledgeShutdown(data['token'] as String));
      return;
    }
    if (_stopping) return;
    if (data['action'] == 'scan') unawaited(_monitor?.retrieveDtcs());
    if (data['action'] == 'acknowledge') {
      unawaited(
        _monitor?.acknowledgeFault(
          presented: Map<String, int>.from(data['presented'] as Map? ?? {}),
        ),
      );
    }
  }

  Future<void> _updateServiceNotification(DiagnosticsMonitor monitor) async {
    final shown = monitor.presentedCriticalFaults;
    await FlutterForegroundTask.updateService(
      notificationTitle: CarCareLocale.text(
        monitor.severeFault
            ? 'Critical vehicle fault'
            : 'CarCare scanner monitoring',
      ),
      notificationText: localizedDiagnostic(
        monitor.severeFault
            ? monitor.criticalAlertText
            : CarCareLocale.text(monitor.error ?? monitor.controller.state),
      ),
      notificationButtons: [
        NotificationButton(
          id: 'stop',
          text: CarCareLocale.text('Stop monitoring'),
        ),
        NotificationButton(
          id: 'acknowledge',
          text: CarCareLocale.text('Silence alert'),
        ),
      ],
    );
    _servicePresented = shown;
  }

  Future<void> _acknowledgeShutdown(String token) async {
    try {
      await _shutdown();
      FlutterForegroundTask.sendDataToMain({'shutdownAck': token});
    } catch (failure) {
      FlutterForegroundTask.sendDataToMain({
        'shutdownAck': token,
        'error': failure.toString(),
      });
    }
  }

  Future<void> _shutdown() {
    _stopping = true;
    final pending = _shutdownFuture;
    if (pending != null) return pending;
    late final Future<void> shutdown;
    shutdown = _drainAndClose().catchError((Object failure, StackTrace stack) {
      // A transient storage/notification failure may be retried. A successful
      // drain stays cached, making repeated shutdown tokens idempotent.
      if (identical(_shutdownFuture, shutdown)) _shutdownFuture = null;
      Error.throwWithStackTrace(failure, stack);
    });
    _shutdownFuture = shutdown;
    return shutdown;
  }

  Future<void> _drainAndClose() async {
    // First cancel any active connect/poll, then allow startup to observe the
    // stopping flag. A second unbind handles a bind that was awaiting storage.
    final initialMonitor = _monitor;
    if (initialMonitor != null) {
      initialMonitor.removeListener(_send);
      await initialMonitor.unbind();
    }
    try {
      await _startup;
    } catch (_) {
      /* Reported by onStart. */
    }
    final monitor = _monitor;
    if (monitor != null) {
      monitor.removeListener(_send);
      await monitor.unbind();
      monitor.dispose();
    }
    _monitor = null;
    await _database?.close();
    _database = null;
  }

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'stop') unawaited(_stopFromNotification());
    if (id == 'acknowledge' && !_stopping) {
      unawaited(_monitor?.acknowledgeFault(presented: _servicePresented));
    }
  }

  Future<void> _stopFromNotification() async {
    try {
      final owner = (await _binding)?['ownerId'];
      if (owner is int) {
        await DiagnosticsMonitor.forgetBackgroundPreference(owner);
      }
      await _shutdown();
      _sendStopped(disabled: true);
      await FlutterForegroundTask.stopService();
    } catch (failure) {
      FlutterForegroundTask.sendDataToMain({
        'runId': _runId,
        'ownerId': _ownerId,
        'vehicleId': _vehicleId,
        'stopError': 'Monitoring shutdown failed: $failure',
      });
    }
  }

  void _sendStopped({String? error, bool disabled = false}) =>
      FlutterForegroundTask.sendDataToMain({
        'runId': _runId,
        'ownerId': _ownerId,
        'vehicleId': _vehicleId,
        'stopped': true,
        'disabled': disabled,
        'error': ?error,
      });

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    try {
      await _shutdown();
      _sendStopped();
    } catch (failure) {
      _sendStopped(error: 'Background shutdown failed: $failure');
      rethrow;
    }
  }
}
