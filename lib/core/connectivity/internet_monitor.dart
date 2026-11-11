import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:internet_connection_checker_plus/internet_connection_checker_plus.dart';

class InternetMonitor extends ChangeNotifier {
  InternetMonitor({InternetConnection? connection})
    : _connection = connection ?? InternetConnection();
  final InternetConnection _connection;
  StreamSubscription<InternetStatus>? _subscription;
  Future<void>? _starting;
  bool _disposed = false;
  int _statusRevision = 0;
  bool? online;
  Future<void> start() => _starting ??= _start();

  Future<void> _start() async {
    if (_disposed) return;
    _subscription = _connection.onStatusChange.listen(
      (status) {
        _statusRevision++;
        _setOnline(status == InternetStatus.connected);
      },
      onError: (Object _) {
        _statusRevision++;
        _setOnline(false);
      },
    );
    final revision = _statusRevision;
    bool connected;
    try {
      // Startup must be able to restore a cached account even when connectivity
      // checks cannot finish. The status stream keeps checking after this wait.
      connected = await _connection.hasInternetAccess.timeout(
        const Duration(seconds: 5),
      );
    } catch (_) {
      connected = false;
    }
    // A newer stream result takes precedence over the initial check.
    if (revision == _statusRevision) _setOnline(connected);
  }

  void _setOnline(bool connected) {
    if (_disposed || online == connected) return;
    online = connected;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription?.cancel());
    super.dispose();
  }
}
