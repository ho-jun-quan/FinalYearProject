import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class SessionTokenStore {
  Future<String?> read();
  Future<void> write(String token);
  Future<void> delete();
}

/// Credential storage. Passwords and password hashes must never be written here.
class SecureSessionTokenStore implements SessionTokenStore {
  SecureSessionTokenStore({
    FlutterSecureStorage? storage,
    this.key = 'carcare.session.v1',
  }) : _storage = storage ?? const FlutterSecureStorage();
  final String key;
  final FlutterSecureStorage _storage;
  @override
  Future<String?> read() => _storage.read(key: key);
  @override
  Future<void> write(String token) => _storage.write(key: key, value: token);
  @override
  Future<void> delete() => _storage.delete(key: key);
}

class MemorySessionTokenStore implements SessionTokenStore {
  String? token;
  @override
  Future<String?> read() async => token;
  @override
  Future<void> write(String token) async {
    this.token = token;
  }

  @override
  Future<void> delete() async {
    token = null;
  }
}
