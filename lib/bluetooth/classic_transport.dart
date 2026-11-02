import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_classic_bluetooth/flutter_classic_bluetooth.dart';

import 'transport.dart';

class ClassicTransport implements ScannerTransport {
  final _bluetooth = FlutterClassicBluetooth();
  final _input = StreamController<Uint8List>.broadcast();
  final _states = StreamController<bool>.broadcast();
  BtcConnection? _connection;
  StreamSubscription<Uint8List>? _bytes;
  StreamSubscription<BtcConnectionState>? _state;
  bool _disposed = false;
  int _generation = 0;

  @override
  Stream<Uint8List> get input => _input.stream;
  @override
  Stream<bool> get connectionChanges => _states.stream;
  @override
  bool get connected => _connection?.isConnected ?? false;

  Future<void> _ready({required bool scan}) async {
    final permissions = {BtcPermission.connect, if (scan) BtcPermission.scan};
    var status = await _bluetooth.checkPermissions(permissions: permissions);
    if (status == BtcPermissionStatus.denied) {
      status = await _bluetooth.requestPermissions(permissions: permissions);
    }
    if (status != BtcPermissionStatus.granted &&
        status != BtcPermissionStatus.notRequired) {
      throw const DebugFailure(
        'Permission denied. Allow Nearby devices in app settings, then retry. On Android 11 or older also allow Location.',
      );
    }
    if (!await _bluetooth.isSupported()) {
      throw const DebugFailure(
        'Bluetooth Classic is unavailable on this device. Use the Pixel 6 Android target.',
      );
    }
    if (!await _bluetooth.isEnabled()) {
      throw const DebugFailure(
        'Bluetooth is disabled. Turn it on in Android Settings, then retry.',
      );
    }
    if (scan &&
        await _bluetooth.isLocationServiceRequired() &&
        !await _bluetooth.isLocationServiceEnabled()) {
      throw const DebugFailure(
        'Enable Android Location services for discovery on Android 11 or older.',
      );
    }
  }

  ScannerDevice _device(BtcDevice d) => ScannerDevice(
    d.address,
    d.displayName,
    paired: d.bondState == BtcBondState.bonded,
    bleOnly: d.type == BtcDeviceType.le,
    sppAdvertised: d.uuids.any(
      (u) => u.toLowerCase() == BtcUuid.spp.toLowerCase(),
    ),
  );

  @override
  Future<List<ScannerDevice>> scan() async {
    try {
      await _ready(scan: true);
      final devices = <String, BtcDevice>{};
      for (final d in await _bluetooth.getPairedDevices()) {
        devices[d.address] = d;
      }
      for (final d in await _bluetooth.scan(
        timeout: const Duration(seconds: 8),
      )) {
        devices[d.address] = devices[d.address]?.mergedWith(d) ?? d;
      }
      return devices.values.map(_device).toList();
    } catch (e) {
      throw _failure(e);
    }
  }

  @override
  Future<void> connect(ScannerDevice device) async {
    final generation = ++_generation;
    await _closeConnection();
    try {
      _checkAttempt(generation);
      await _ready(scan: false);
      _checkAttempt(generation);
      if (device.bleOnly) {
        throw const DebugFailure(
          'Protocol mismatch: this device reports BLE only. This app requires Classic SPP; confirm the scanner variant with Kingbolen.',
        );
      }
      final paired = await _bluetooth.getPairedDevices();
      if (!paired.any((d) => d.address == device.address)) {
        throw const DebugFailure(
          'Scanner is not paired. Pair it in Android Bluetooth Settings using the scanner PIN (documented SC02-M04 PIN: 1234), then scan again.',
        );
      }
      await _bluetooth.stopDiscovery();
      _checkAttempt(generation);
      final connection = await _bluetooth.connect(
        address: device.address,
        uuid: BtcUuid.spp,
        timeout: const Duration(seconds: 12),
      );
      if (_disposed || generation != _generation) {
        try {
          await connection.close();
        } finally {
          connection.dispose();
        }
        throw const DebugFailure('Connection cancelled.');
      }
      _connection = connection;
      _bytes = connection.input.listen(
        (data) {
          if (!_disposed &&
              generation == _generation &&
              identical(_connection, connection)) {
            _input.add(data);
          }
        },
        onError: (Object error) {
          if (!_disposed &&
              generation == _generation &&
              identical(_connection, connection) &&
              _input.hasListener) {
            _input.addError(_failure(error));
          }
        },
        onDone: () {
          if (!_disposed &&
              generation == _generation &&
              identical(_connection, connection)) {
            _states.add(false);
          }
        },
      );
      _state = connection.stateStream.listen((state) {
        if (!_disposed &&
            generation == _generation &&
            identical(_connection, connection)) {
          _states.add(state == BtcConnectionState.connected);
        }
      });
      _states.add(true);
    } catch (e) {
      throw _failure(e);
    }
  }

  void _checkAttempt(int generation) {
    if (_disposed || generation != _generation) {
      throw const DebugFailure('Connection cancelled.');
    }
  }

  DebugFailure _failure(Object e) {
    if (e is DebugFailure) return e;
    if (e is BtcConnectionException) {
      return DebugFailure(
        'Connection failed: ${e.cause.description} Check power, pairing and close other OBD apps. If SPP is unavailable, confirm the Bluetooth variant with Kingbolen.',
      );
    }
    if (e is BtcPermissionException) {
      return const DebugFailure(
        'Bluetooth permission denied. Allow Nearby devices in app settings.',
      );
    }
    if (e is BtcDisabledException) {
      return const DebugFailure(
        'Bluetooth is off. Enable it in Android Settings.',
      );
    }
    if (e is BtcTimeoutException || e is TimeoutException) {
      return const DebugFailure(
        'Bluetooth timeout. Check scanner power and range, then reconnect.',
      );
    }
    return DebugFailure(
      'Bluetooth error: $e. Check power, pairing and permissions, then retry.',
    );
  }

  @override
  Future<void> write(Uint8List bytes) async {
    final connection = _connection;
    if (connection == null || !connection.isConnected) {
      throw const DebugFailure('Scanner disconnected. Reconnect first.');
    }
    try {
      await connection.output.add(bytes);
    } catch (e) {
      throw _failure(e);
    }
  }

  @override
  Future<void> disconnect() async {
    _generation++;
    await _closeConnection();
  }

  Future<void> _closeConnection() async {
    final generation = _generation;
    final bytes = _bytes;
    final state = _state;
    final connection = _connection;
    _bytes = null;
    _state = null;
    _connection = null;
    try {
      await bytes?.cancel();
    } finally {
      try {
        await state?.cancel();
      } finally {
        try {
          await connection?.close();
        } finally {
          connection?.dispose();
          if (!_disposed && generation == _generation && _connection == null) {
            _states.add(false);
          }
        }
      }
    }
  }

  @override
  Future<void> openSettings() async {
    await _bluetooth.openAppSettings();
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    try {
      await _bluetooth.stopDiscovery();
    } finally {
      try {
        await disconnect();
      } finally {
        await _input.close();
        await _states.close();
      }
    }
  }
}
