import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../../bluetooth/classic_transport.dart';
import '../../bluetooth/transport.dart';
import '../../models/vehicle_protocol_catalog.dart';
import '../../obd/obd_session.dart';
import '../../ui/debug_controller.dart';
import '../vehicles/vehicles.dart';
import 'background_diagnostics.dart';
import 'dtc_catalog.dart';
import 'fault_notifications.dart';
import 'speed_distance.dart';
import 'telemetry_repository.dart';

typedef DiagnosticAlert = Future<void> Function(
  String title,
  String body, {
  bool severe,
});

/// Customer adapter around Task 1. Only one socket owner is active: the UI
/// controller, or a dedicated Android foreground-service Flutter engine.
class DiagnosticsMonitor extends ChangeNotifier with WidgetsBindingObserver {
  DiagnosticsMonitor({
    required this.telemetry,
    required this.onAlert,
    ScannerTransport? transport,
    this.backgroundWorker = false,
    Future<void> Function()? cancelAlarm,
  }) : _cancelAlarm = cancelAlarm ?? FaultNotifications.cancelAlarm,
       controller = DebugController(transport ?? ClassicTransport()) {
    controller.addListener(_capture);
    _timer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_tick()),
    );
    if (!backgroundWorker) {
      WidgetsBinding.instance.addObserver(this);
      FlutterForegroundTask.initCommunicationPort();
      FlutterForegroundTask.addTaskDataCallback(_receiveBackground);
    }
  }

  static const bindingKey = 'carcare.diagnostics.binding';
  final TelemetryRepository telemetry;
  final DiagnosticAlert onAlert;
  final DebugController controller;
  final bool backgroundWorker;
  final Future<void> Function() _cancelAlarm;
  int _bindingGeneration = 0;
  int _bindingRequest = 0;
  Future<void>? _startingBackground;
  Future<void>? _stoppingBackground;
  Completer<void>? _shutdownAck;
  String? _shutdownToken;
  Timer? _timer;
  int? _ownerId;
  String? _vehicleId;
  String? _scannerAddress;
  String? _scannerName;
  bool _disposed = false;
  bool _backgroundEnabled = false;
  bool _backgroundElmVerified = false;
  bool _backgroundEcuVerified = false;
  bool _autoReconnect = false;
  bool _connecting = false;
  bool _severeFault = false;
  bool _appResumed = true;
  int _retryCount = 0;
  DateTime _nextReconnect = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastDtcAttempt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _lastDtcSaved;
  final Map<String, DateTime> _lastSampleSaved = {};
  final _distance = SpeedDistanceAccumulator();
  Vehicle? _odometerVehicle;
  int _odometerVersion = 0;
  Future<void> _writes = Future.value();
  String _faultSignature = '';
  String? _error;
  List<DtcDefinition> _activeFaults = [];

  int? get boundOwnerId => _ownerId;
  String? get boundVehicleId => _vehicleId;
  bool get backgroundEnabled => _backgroundEnabled;
  bool get backgroundStorageInUse =>
      _backgroundEnabled ||
      _startingBackground != null ||
      _stoppingBackground != null;
  Future<void> Function()? beforeBackgroundStart;
  Vehicle? get odometerVehicle => _odometerVehicle;
  int get odometerVersion => _odometerVersion;
  bool get severeFault => _severeFault;
  bool get elmVerified =>
      _ownerId != null &&
      (_backgroundEnabled ? _backgroundElmVerified : controller.elmVerified);
  bool get ecuVerified =>
      _ownerId != null &&
      (_backgroundEnabled ? _backgroundEcuVerified : controller.ecuVerified);
  List<DtcDefinition> get activeFaults => List.unmodifiable(_activeFaults);
  String? get error => _error ?? controller.error;
  String get monitoringDescription => _backgroundEnabled
      ? 'Android foreground monitoring is active. The persistent notification can stop monitoring. Android force-stop ends monitoring.'
      : 'Monitoring runs while CarCare is visible. Enable background monitoring explicitly to continue with an Android foreground-service notification.';

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> bind({
    required int ownerId,
    required String vehicleId,
    required String? scannerAddress,
    required String? scannerName,
  }) async {
    final request = ++_bindingRequest;
    if (_ownerId == ownerId && _vehicleId == vehicleId) {
      if (_scannerAddress != scannerAddress) await disconnect();
      if (request != _bindingRequest) return;
      _scannerAddress = scannerAddress;
      _scannerName = scannerName;
      return;
    }
    await _clearBinding();
    if (request != _bindingRequest || _disposed) return;
    _ownerId = ownerId;
    _vehicleId = vehicleId;
    _scannerAddress = scannerAddress;
    _scannerName = scannerName;
    final vehicles = await LocalVehicleRepository(telemetry.store)
        .list(ownerId);
    if (request != _bindingRequest ||
        _ownerId != ownerId ||
        _vehicleId != vehicleId) {
      return;
    }
    _odometerVehicle = vehicles
        .where((vehicle) => vehicle.id == vehicleId)
        .firstOrNull;
    _odometerVersion++;
    _distance.reset();
    final latest = await telemetry.latestFaults(ownerId, vehicleId);
    if (request != _bindingRequest ||
        _ownerId != ownerId ||
        _vehicleId != vehicleId) {
      return;
    }
    _activeFaults = latest?.definitions ?? [];
    _lastSampleSaved.clear();
    _lastDtcSaved = null;
    _faultSignature = '';
    _error = null;
    _notify();
  }

  Future<void> unbind() {
    ++_bindingRequest;
    return _clearBinding();
  }

  Future<void> _clearBinding() async {
    // Invalidate identity synchronously: queued old samples may finish saving,
    // but cannot emit an alert for a newly selected vehicle or signed-out user.
    ++_bindingGeneration;
    _distance.reset();
    _odometerVehicle = null;
    _odometerVersion++;
    _ownerId = null;
    _vehicleId = null;
    _autoReconnect = false;
    await controller.disconnect();
    if (!backgroundWorker) {
      try {
        await stopBackground();
      } on MissingPluginException {
        // A real Android configuration failure must block unsafe logout.
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) rethrow;
        // Non-Android host; tests inject an alarm implementation explicitly.
      }
    }
    await _writes;
    await _cancelAlarm();
    _scannerAddress = null;
    _scannerName = null;
    _activeFaults = [];
    _severeFault = false;
    _error = null;
    _faultSignature = '';
    _lastSampleSaved.clear();
    _lastDtcSaved = null;
    controller.selected = null;
    controller.devices = [];
    controller.logs.clear();
    controller.records.clear();
    _resetMirroredState('Disconnected');
    _notify();
  }

  Future<void> scan() async {
    if (_backgroundEnabled || _startingBackground != null) {
      await stopBackground();
    }
    if (controller.bluetoothConnected) await controller.disconnect();
    _autoReconnect = false;
    await controller.scan();
  }

  Future<void> connectDevice(ScannerDevice device) async {
    if (_ownerId == null || _vehicleId == null) {
      _error = 'Select a vehicle before connecting a scanner.';
      _notify();
      return;
    }
    if (_backgroundEnabled || _startingBackground != null) {
      await stopBackground();
    }
    _scannerAddress = device.address;
    _scannerName = device.name;
    _autoReconnect = true;
    _retryCount = 0;
    _error = null;
    await _connect(device);
  }

  Future<void> connectSaved() async {
    final address = _scannerAddress;
    if (address == null || address.isEmpty) {
      _error = 'No scanner is saved for this vehicle. Discover and select a paired scanner.';
      _notify();
      return;
    }
    await connectDevice(
      ScannerDevice(address, _scannerName ?? 'Saved scanner', paired: true),
    );
  }

  Future<void> _connect(ScannerDevice device) async {
    if (_connecting || controller.busy || _disposed) return;
    _connecting = true;
    try {
      await controller.connect(device);
      if (controller.ready) {
        _retryCount = 0;
        _lastDtcAttempt = DateTime.fromMillisecondsSinceEpoch(0);
      } else {
        _retryCount++;
      }
      _nextReconnect = DateTime.now().add(
        Duration(seconds: 5 * (1 << _retryCount.clamp(0, 4).toInt())),
      );
    } finally {
      _connecting = false;
      _notify();
    }
  }

  Future<void> disconnect() async {
    _autoReconnect = false;
    if (_backgroundEnabled || _startingBackground != null) {
      await stopBackground();
    }
    await controller.disconnect();
    _distance.reset();
    await _writes;
  }

  /// Replace an estimate only after the active socket owner drains its writes.
  /// This also prevents the background engine from racing a manual correction.
  Future<Vehicle> correctOdometer(int ownerId, String vehicleId, int mileage) =>
      _changeVehicle(
        ownerId,
        vehicleId,
        () =>
            LocalVehicleRepository(telemetry.store)
                .overrideMileage(ownerId, vehicleId, mileage),
      );

  Future<Vehicle> saveVehicleRecord(
    int ownerId,
    Vehicle vehicle, {
    int? odometerCorrection,
    bool resumeMonitoring = true,
  }) => _changeVehicle(ownerId, vehicle.id, () async {
    final repository = LocalVehicleRepository(telemetry.store);
    await repository.save(ownerId, vehicle);
    if (odometerCorrection != null) {
      return repository.overrideMileage(
        ownerId,
        vehicle.id,
        odometerCorrection,
      );
    }
    return (await repository.list(ownerId))
        .firstWhere((item) => item.id == vehicle.id);
  }, resumeMonitoring: resumeMonitoring);

  Future<Vehicle> _changeVehicle(
    int ownerId,
    String vehicleId,
    Future<Vehicle> Function() write, {
    bool resumeMonitoring = true,
  }) async {
    final bound = ownerId == _ownerId && vehicleId == _vehicleId;
    final resumeBackground = bound && _backgroundEnabled;
    final resumeConnection = bound && (controller.ready || resumeBackground);
    if (bound) await disconnect();
    try {
      final updated = await write();
      if (bound && ownerId == _ownerId && vehicleId == _vehicleId) {
        _odometerVehicle = updated;
        _scannerAddress = updated.scannerAddress;
        _scannerName = updated.scannerName;
        _odometerVersion++;
        _distance.reset();
        _notify();
      }
      return updated;
    } finally {
      if (resumeMonitoring &&
          resumeConnection &&
          (backgroundWorker || _appResumed || resumeBackground) &&
          ownerId == _ownerId &&
          vehicleId == _vehicleId &&
          _scannerAddress != null) {
        await connectSaved();
        if (resumeBackground && controller.ready) await startBackground();
      }
    }
  }

  Future<void> retrieveDtcs() async {
    if (_backgroundEnabled) {
      FlutterForegroundTask.sendDataToTask({'action': 'scan'});
    } else {
      await controller.retrieveDtcs();
      await _writes;
    }
  }

  Future<void> _tick() async {
    if (_disposed ||
        _ownerId == null ||
        _backgroundEnabled ||
        (!backgroundWorker && !_appResumed) ||
        controller.busy ||
        _connecting) {
      return;
    }
    final now = DateTime.now();
    if (controller.ready) {
      if (controller.dtcAvailable &&
          now.difference(_lastDtcAttempt).inSeconds >= 45) {
        _lastDtcAttempt = now;
        await controller.retrieveDtcs();
      }
    } else if (_autoReconnect &&
        !controller.bluetoothConnected &&
        _retryCount < 5 &&
        !now.isBefore(_nextReconnect) &&
        _scannerAddress != null) {
      await _connect(
        ScannerDevice(
          _scannerAddress!,
          _scannerName ?? 'Saved scanner',
          paired: true,
        ),
      );
    } else if (_autoReconnect && _retryCount >= 5) {
      _autoReconnect = false;
      _error = 'Automatic reconnect paused after 5 failed attempts. Check power, pairing and ignition, then tap Reconnect.';
      _notify();
    }
  }

  void _enqueue(Future<void> Function() work) {
    _writes = _writes.then((_) => work()).catchError((Object failure) {
      _error = 'Could not save diagnostic data: $failure';
      _notify();
    });
  }

  void _capture() {
    _notify();
    if (_backgroundEnabled || _ownerId == null || _vehicleId == null) return;
    final ownerId = _ownerId!;
    final vehicleId = _vehicleId!;
    _captureDistance(ownerId, vehicleId);
    final readings = <String, ObdReading?>{
      'rpm': controller.rpm,
      'fuel': controller.fuel,
      'speed': controller.speed,
      for (final entry in controller.ems700Readings.entries)
        'ems700:${entry.key}': entry.value,
    };
    for (final entry in readings.entries) {
      final reading = entry.value;
      if (reading == null ||
          reading.value == null ||
          reading.error != null ||
          reading.unsupported ||
          reading.supportUnknown ||
          reading.failure != null) {
        continue;
      }
      final last = _lastSampleSaved[entry.key];
      if (last != null && reading.timestamp.difference(last).inSeconds < 15) {
        continue;
      }
      _lastSampleSaved[entry.key] = reading.timestamp;
      _enqueue(() async {
        await telemetry.saveReading(ownerId, vehicleId, entry.key, reading);
      });
    }
    final time = controller.dtcTime;
    final codes = controller.dtcs;
    if (time != null &&
        codes != null &&
        time != _lastDtcSaved &&
        controller.dtcError == null) {
      _lastDtcSaved = time;
      final captured = List<String>.from(codes);
      _enqueue(() async {
        final snapshot = await telemetry.saveDtcs(
          ownerId,
          vehicleId,
          captured,
          time,
        );
        if (_ownerId != ownerId || _vehicleId != vehicleId || _disposed) return;
        _activeFaults = snapshot.definitions;
        final signature = snapshot.codes.join(',');
        if (signature != _faultSignature) {
          _faultSignature = signature;
          _severeFault = _severeFault || snapshot.severe;
          if (snapshot.codes.isNotEmpty) {
            await onAlert(
              snapshot.severe
                  ? 'Severe vehicle fault reported'
                  : 'Vehicle fault reported',
              '${snapshot.codes.join(', ')}. ${snapshot.definitions.firstWhere((fault) => fault.severe, orElse: () => snapshot.definitions.first).advice}',
              severe: snapshot.severe,
            );
          }
        }
        _notify();
      });
    }
  }

  void _captureDistance(int ownerId, String vehicleId) {
    if (!controller.ready || !controller.bluetoothConnected) {
      _distance.reset();
      return;
    }
    final vehicle = _odometerVehicle;
    if (vehicle == null) return;
    final distanceKm = _distance.add(controller.speed, now: DateTime.now());
    if (distanceKm <= 0) return;
    final generation = _bindingGeneration;
    _enqueue(() async {
      final updated = await LocalVehicleRepository(telemetry.store)
          .addEstimatedDistance(
            ownerId,
            vehicleId,
            distanceKm,
            expectedOdometerRevision: vehicle.odometerRevision,
          );
      if (_disposed ||
          generation != _bindingGeneration ||
          _ownerId != ownerId ||
          _vehicleId != vehicleId) {
        return;
      }
      if (updated == null) {
        _distance.reset();
        final vehicles = await LocalVehicleRepository(telemetry.store)
            .list(ownerId);
        _odometerVehicle = vehicles
            .where((item) => item.id == vehicleId)
            .firstOrNull;
      } else {
        _odometerVehicle = updated;
      }
      _odometerVersion++;
      _notify();
    });
  }

  Future<void> acknowledgeFault() async {
    _severeFault = false;
    await _cancelAlarm();
    if (_backgroundEnabled) {
      FlutterForegroundTask.sendDataToTask({'action': 'acknowledge'});
    }
    _notify();
  }

  Future<void> startBackground() {
    final pending = _startingBackground;
    if (pending != null) return pending;
    if (backgroundWorker || _backgroundEnabled) return Future.value();
    final generation = _bindingGeneration;
    late final Future<void> starting;
    starting = _startBackground(generation).whenComplete(() {
      if (identical(_startingBackground, starting)) _startingBackground = null;
      _notify();
    });
    _startingBackground = starting;
    return starting;
  }

  Future<void> _startBackground(int generation) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      throw UnsupportedError(
        'Background Bluetooth monitoring requires Android.',
      );
    }
    final stopping = _stoppingBackground;
    if (stopping != null) await stopping;
    await beforeBackgroundStart?.call();
    final ownerId = _ownerId;
    final vehicleId = _vehicleId;
    final address = _scannerAddress;
    final name = _scannerName;
    bool current() =>
        !_disposed &&
        generation == _bindingGeneration &&
        ownerId == _ownerId &&
        vehicleId == _vehicleId &&
        address == _scannerAddress;
    if (!current()) return;
    if (ownerId == null || vehicleId == null || address == null) {
      throw StateError('Select a vehicle and save a paired scanner first.');
    }
    // Permission dialogs require the visible Activity, not the service engine.
    if (!controller.ready) {
      await _connect(
        ScannerDevice(address, name ?? 'Saved scanner', paired: true),
      );
    }
    if (!current()) return;
    if (!controller.ready) {
      throw StateError(
        error ?? 'Connect the scanner successfully before enabling background monitoring.',
      );
    }
    var permission = await FlutterForegroundTask.checkNotificationPermission();
    if (!current()) return;
    if (permission != NotificationPermission.granted) {
      permission = await FlutterForegroundTask.requestNotificationPermission();
    }
    if (!current()) return;
    if (permission != NotificationPermission.granted) {
      throw StateError(
        'Allow notifications to enable visible background monitoring.',
      );
    }
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'carcare_monitoring',
        channelName: 'CarCare scanner monitoring',
        channelDescription:
            'Visible Bluetooth monitoring for the selected vehicle.',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(5000),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: false,
      ),
    );
    final binding = <String, Object?>{
      'ownerId': ownerId,
      'vehicleId': vehicleId,
      'scannerAddress': address,
      'scannerName': name,
      'protocolId': controller.selectedProtocolOption?.id,
    };
    final saved = await FlutterForegroundTask.saveData(
      key: bindingKey,
      value: jsonEncode(binding),
    );
    if (!current()) {
      return; // The waiting stop call removes cancelled handoff data.
    }
    if (!saved) {
      throw StateError('Could not save the background scanner binding.');
    }
    await controller.disconnect();
    await _writes;
    if (!current()) return;
    _backgroundEnabled = true;
    _autoReconnect = false;
    try {
      final result = await FlutterForegroundTask.startService(
        serviceId: 4096,
        serviceTypes: [ForegroundServiceTypes.connectedDevice],
        notificationTitle: 'CarCare scanner monitoring',
        notificationText:
            'Connecting to the saved scanner. Tap to view status.',
        notificationButtons: const [
          NotificationButton(id: 'stop', text: 'Stop monitoring'),
          NotificationButton(id: 'acknowledge', text: 'Silence alert'),
        ],
        callback: startCarCareDiagnostics,
      );
      if (result is ServiceRequestFailure) {
        throw StateError(result.error.toString());
      }
      // Cancellation during native startup is drained by the waiting stop call.
    } catch (failure) {
      _backgroundEnabled = await FlutterForegroundTask.isRunningService;
      if (!_backgroundEnabled) {
        await FlutterForegroundTask.removeData(key: bindingKey);
      }
      _error = 'Background monitoring could not start: $failure';
      _notify();
      rethrow;
    }
    _notify();
  }

  Future<void> stopBackground() {
    if (backgroundWorker) return Future.value();
    ++_bindingGeneration;
    _autoReconnect = false;
    final pending = _stoppingBackground;
    if (pending != null) return pending;
    late final Future<void> stopping;
    stopping = _stopBackground().whenComplete(() {
      if (identical(_stoppingBackground, stopping)) _stoppingBackground = null;
      _notify();
    });
    _stoppingBackground = stopping;
    return stopping;
  }

  Future<void> _stopBackground() async {
    final starting = _startingBackground;
    if (starting != null) {
      await controller.disconnect(); // Cancels a pending Task 1 handshake.
      try {
        await starting;
      } catch (_) {
        /* Still retire any native worker. */
      }
    }
    try {
      if (await FlutterForegroundTask.isRunningService) {
        // Native isRunning=false does not imply Dart onDestroy has drained.
        // A worker ACK confirms its socket, queued writes and DB are closed.
        await _drainWorker();
        if (await FlutterForegroundTask.isRunningService) {
          final result = await FlutterForegroundTask.stopService();
          if (result is ServiceRequestFailure) {
            throw StateError(
              'Could not stop background monitoring: ${result.error}',
            );
          }
        }
      }
      await FlutterForegroundTask.removeData(key: bindingKey);
      _backgroundEnabled = false;
      _resetMirroredState('Disconnected');
      await _cancelAlarm();
      _notify();
    } catch (failure) {
      _error =
          'Monitoring shutdown was not confirmed: $failure. Retry Stop monitoring before signing out.';
      _notify();
      rethrow;
    }
  }

  Future<void> _drainWorker() async {
    final ack = Completer<void>();
    final token = DateTime.now().microsecondsSinceEpoch.toString();
    _shutdownAck = ack;
    _shutdownToken = token;
    void request() => FlutterForegroundTask.sendDataToTask({
      'action': 'shutdown',
      'token': token,
    });
    request();
    // Service startup can precede TaskHandler registration. Repeat idempotently.
    final retry = Timer.periodic(
      const Duration(milliseconds: 300),
      (_) => request(),
    );
    try {
      await ack.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () {
          throw StateError(
            'The background worker did not acknowledge a safe shutdown',
          );
        },
      );
    } finally {
      retry.cancel();
      if (identical(_shutdownAck, ack)) {
        _shutdownAck = null;
        _shutdownToken = null;
      }
    }
  }

  void _resetMirroredState(String state) {
    _distance.reset();
    _backgroundElmVerified = _backgroundEcuVerified = false;
    controller.ready = controller.bluetoothConnected = controller.busy = false;
    controller.state = state;
    controller.rpm = controller.fuel = null;
    controller.speed = null;
    controller.ems700Readings.clear();
    controller.dtcs = null;
    controller.dtcTime = null;
    controller.dtcError = null;
    controller.dtcAvailable = false;
    controller.dtcLimitation = null;
  }

  void _receiveBackground(Object data) {
    if (data is Map &&
        data['shutdownAck'] == _shutdownToken &&
        _shutdownAck != null) {
      final ack = _shutdownAck!;
      if (!ack.isCompleted) {
        final failure = data['error'];
        if (failure == null) {
          ack.complete();
        } else {
          ack.completeError(StateError('Worker shutdown failed: $failure'));
        }
      }
      return;
    }
    if (data is! Map ||
        data['ownerId'] != _ownerId ||
        data['vehicleId'] != _vehicleId ||
        !_backgroundEnabled) {
      return;
    }
    if (data['stopped'] == true) {
      _error = data['error'] as String? ?? _error;
      _backgroundEnabled = false;
      _resetMirroredState('Background monitoring stopped');
      _notify();
      return;
    }
    controller.state = 'Background: ${data['state']}';
    controller.ready = data['ready'] == true;
    _backgroundElmVerified = data['elmVerified'] == true;
    _backgroundEcuVerified = data['ecuVerified'] == true;
    controller.bluetoothConnected = data['connected'] == true;
    controller.busy = data['busy'] == true;
    controller.error = data['error'] as String?;
    controller.dtcAvailable = data['dtcAvailable'] == true;
    controller.dtcError = data['dtcError'] as String?;
    controller.dtcLimitation = data['dtcLimitation'] as String?;
    controller.rpm = _decodeReading(data['rpm']);
    controller.fuel = _decodeReading(data['fuel']);
    controller.speed = _decodeReading(data['speed']);
    final odometer = data['odometer'];
    if (odometer is Map) {
      final vehicle = Vehicle.fromJson(Map<String, Object?>.from(odometer));
      if (vehicle.ownerId == _ownerId &&
          vehicle.id == _vehicleId &&
          (_odometerVehicle?.estimatedOdometerKm !=
                  vehicle.estimatedOdometerKm ||
              _odometerVehicle?.odometerRevision != vehicle.odometerRevision)) {
        _odometerVehicle = vehicle;
        _odometerVersion++;
      }
    }
    controller.dtcs = (data['codes'] as List?)?.cast<String>();
    controller.dtcTime = data['dtcTime'] is String
        ? DateTime.parse(data['dtcTime'] as String)
        : null;
    _activeFaults = (controller.dtcs ?? []).map(DtcCatalog.lookup).toList();
    _severeFault = data['severe'] == true;
    _error = data['error'] as String?;
    _notify();
  }

  static ObdReading? _decodeReading(Object? data) {
    if (data is! Map) return null;
    return ObdReading(
      (data['value'] as num?)?.toDouble(),
      data['unit'] as String,
      DateTime.parse(data['time'] as String),
      error: data['error'] as String?,
      unsupported: data['unsupported'] == true,
      supportUnknown: data['supportUnknown'] == true,
    );
  }

  Map<String, Object?> backgroundSnapshot() => {
    'ownerId': _ownerId,
    'vehicleId': _vehicleId,
    'state': controller.state,
    'ready': controller.ready,
    'connected': controller.bluetoothConnected,
    'elmVerified': controller.elmVerified,
    'ecuVerified': controller.ready && controller.ecuVerified,
    'busy': controller.busy,
    'error': error,
    'dtcAvailable': controller.dtcAvailable,
    'dtcError': controller.dtcError,
    'dtcLimitation': controller.dtcLimitation,
    'rpm': _encodeReading(controller.rpm),
    'fuel': _encodeReading(controller.fuel),
    'speed': _encodeReading(controller.speed),
    'odometer': _odometerVehicle?.toJson(),
    'codes': controller.dtcs,
    'dtcTime': controller.dtcTime?.toIso8601String(),
    'severe': _severeFault,
  };

  static Map<String, Object?>? _encodeReading(ObdReading? reading) =>
      reading == null
      ? null
      : {
          'value': reading.value,
          'unit': reading.unit,
          'time': reading.timestamp.toIso8601String(),
          'error': reading.error,
          'unsupported': reading.unsupported,
          'supportUnknown': reading.supportUnknown,
        };

  Future<void> restoreProtocol(String? id) async {
    if (id == null) return;
    for (final option in VehicleProtocolCatalog.allOptions) {
      if (option.id == id) {
        await controller.selectProtocolOption(option, reconnect: false);
        return;
      }
    }
  }

  Future<void> reloadStoredOdometer() async {
    if (backgroundStorageInUse) return;
    final owner = _ownerId, id = _vehicleId;
    if (owner == null || id == null) return;
    _enqueue(() async {
      final saved = (await LocalVehicleRepository(telemetry.store).list(owner))
          .where((v) => v.id == id)
          .firstOrNull;
      if (_ownerId != owner || _vehicleId != id || backgroundStorageInUse) {
        return;
      }
      if (saved != null &&
          saved.toJson().toString() != _odometerVehicle?.toJson().toString()) {
        _distance.reset();
      }
      _odometerVehicle = saved;
      _odometerVersion++;
      _notify();
    });
    await _writes;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appResumed = state == AppLifecycleState.resumed;
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached) &&
        !_backgroundEnabled) {
      unawaited(controller.disconnect(preserveError: true));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    if (!backgroundWorker) {
      WidgetsBinding.instance.removeObserver(this);
      FlutterForegroundTask.removeTaskDataCallback(_receiveBackground);
    }
    controller.removeListener(_capture);
    controller.dispose();
    super.dispose();
  }
}
