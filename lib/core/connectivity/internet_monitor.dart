import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:internet_connection_checker_plus/internet_connection_checker_plus.dart';

class InternetMonitor extends ChangeNotifier {
  InternetMonitor({InternetConnection? connection})
    : _connection = connection ?? InternetConnection();
  final InternetConnection _connection;
  StreamSubscription<InternetStatus>? _subscription;
  bool? online;
  Future<void> start() async {
    _subscription = _connection.onStatusChange.listen(
      (status) {
        online = status == InternetStatus.connected;
        notifyListeners();
      },
      onError: (Object _) {
        online = false;
        notifyListeners();
      },
    );
    try {
      online = await _connection.hasInternetAccess;
    } catch (_) {
      online = false;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }
}
