import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/storage/local_database.dart';
import 'session_token_store.dart';
export 'session_token_store.dart';

class Account {
  const Account({
    required this.id,
    required this.name,
    required this.email,
    this.phone,
    this.status = 1,
  });
  final int id;
  final String name;
  final String email;
  final String? phone;
  final int status;
  factory Account.fromMap(Map<String, Object?> map) => Account(
    id: map['id']! as int,
    name: map['name']! as String,
    email: map['email']! as String,
    phone: map['phone'] as String?,
    status: (map['status'] as num?)?.toInt() ?? 1,
  );
}

class AuthException implements Exception {
  const AuthException(this.message, {this.lockedUntil});
  final String message;
  final DateTime? lockedUntil;
  bool get requiresEmailVerification => false;
  @override
  String toString() => message;
}

class EmailVerificationRequiredException extends AuthException {
  const EmailVerificationRequiredException()
    : super(
        'Activate your account using the link in your email, then sign in.',
      );

  @override
  bool get requiresEmailVerification => true;
}

/// Registration either signs in or reports a pending outcome from an older API.
class AccountRegistrationResult {
  const AccountRegistrationResult({
    required this.email,
    required this.verificationRequired,
    this.account,
    this.verificationEmailSent,
    this.verificationErrorCode,
  });

  final String email;
  final bool verificationRequired;
  final Account? account;
  final bool? verificationEmailSent;
  final String? verificationErrorCode;
}

/// Compatibility with account APIs that require verification before sign-in.
abstract interface class EmailVerificationRepository {
  Future<AccountRegistrationResult> registerWithVerification({
    required String name,
    required String email,
    required String password,
  });
  Future<void> resendEmailVerification(String email);
}

abstract final class AuthValidation {
  static String? name(String? value) {
    final name = value?.trim() ?? '';
    return name.length < 2 || name.length > 80
        ? 'Enter a name between 2 and 80 characters.'
        : null;
  }

  static String? email(String? value) {
    final email = value?.trim() ?? '';
    return email.length > 254 ||
            !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)
        ? 'Enter a valid email address.'
        : null;
  }

  static String? password(String? value) {
    final password = value ?? '';
    if (password.length < 8 ||
        password.length > 128 ||
        !RegExp(r'[A-Z]').hasMatch(password) ||
        !RegExp(r'[a-z]').hasMatch(password) ||
        !RegExp(r'[0-9]').hasMatch(password) ||
        !RegExp(r'[^A-Za-z0-9\s]').hasMatch(password)) {
      return 'Use 8–128 characters with upper/lowercase, a number and a symbol.';
    }
    return null;
  }
}

abstract interface class AuthRepository {
  Account? get currentUser;
  Future<Account> register({
    required String name,
    required String email,
    required String password,
  });
  Future<Account> login(
    String email,
    String password, {
    required bool rememberMe,
  });
  Future<Account?> restoreSession();
  Future<void> logout();
  Future<Account> updateProfile({required String name, required String email});
  Future<void> changePassword(String newPassword);
  Future<void> deleteAccount();
}

/// Optional cloud-account capabilities; local repositories and test doubles keep
/// the original account contract.
abstract interface class RemoteAccountRepository {
  bool get isRemote;
  Future<void> requestPasswordRecovery(String email);
  Future<void> resetPasswordWithCode({
    required String email,
    required String token,
    required String newPassword,
  });
}

abstract interface class RemoteContactProfile {
  Future<Account> updateContactProfile({
    required String name,
    required String email,
    String? phone,
  });
}

/// Cloud availability is separate from the identity used by local features.
abstract interface class AccountServiceAvailability {
  bool get isOffline;
  Stream<void> get onAvailabilityChanged;
  Future<void> revalidateSession();
}

/// Invalid credentials/expired remembered sessions must also stop vehicle work.
abstract interface class AccountSessionLifecycle {
  Stream<void> get onSessionInvalidated;

  /// After disposal, completes when pending work and resource cleanup finish.
  Future<void> get settledFuture;
  void dispose();
}

/// Offline authentication with salted PBKDF2 hashes and expiring session tokens.
/// Email verification/recovery requires real infrastructure and is not simulated.
class LocalAuthRepository implements AuthRepository {
  LocalAuthRepository(
    this.localDatabase, {
    SessionTokenStore? tokenStore,
    DateTime Function()? clock,
  }) : _tokenStore = tokenStore ?? SecureSessionTokenStore(),
       _clock = clock ?? DateTime.now;
  static const passwordIterations = 210000;
  static const lockoutDuration = Duration(minutes: 15);
  static const rememberedSessionDuration = Duration(days: 30);
  final LocalDatabase localDatabase;
  final SessionTokenStore _tokenStore;
  final DateTime Function() _clock;
  final Random _random = Random.secure();
  Future<void> _operations = Future<void>.value();
  Account? _currentUser;
  String? _sessionToken;
  bool _rememberSession = false;
  @override
  Account? get currentUser => _currentUser;

  // Serialize rapid taps in addition to transactional persisted attempt counters.
  Future<T> _serialized<T>(Future<T> Function() operation) {
    final result = Completer<T>();
    _operations = _operations.then((_) async {
      try {
        result.complete(await operation());
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    return result.future;
  }

  DateTime get _now => _clock().toUtc();
  String _randomToken(int length) =>
      base64UrlEncode(List<int>.generate(length, (_) => _random.nextInt(256)));
  Future<String> _derive(String password, String salt, int iterations) async {
    final algorithm = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    final key = await algorithm.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: base64Url.decode(salt),
    );
    return base64UrlEncode(await key.extractBytes());
  }

  Future<String> _tokenHash(String token) async =>
      base64UrlEncode((await Sha256().hash(utf8.encode(token))).bytes);
  bool _sameHash(String first, String second) {
    final a = utf8.encode(first), b = utf8.encode(second);
    var difference = a.length ^ b.length;
    for (var i = 0; i < a.length; i++) {
      difference |= a[i] ^ (i < b.length ? b[i] : 0);
    }
    return difference == 0;
  }

  Future<bool> _matches(String password, Map<String, Object?> row) async =>
      _sameHash(
        await _derive(
          password,
          row['password_salt']! as String,
          row['password_iterations']! as int,
        ),
        row['password_hash']! as String,
      );
  static String _normalizedEmail(String email) => email.trim().toLowerCase();

  @override
  Future<Account> register({
    required String name,
    required String email,
    required String password,
  }) => _serialized(() async {
    final validation =
        AuthValidation.name(name) ??
        AuthValidation.email(email) ??
        AuthValidation.password(password);
    if (validation != null) throw AuthException(validation);
    final db = await localDatabase.database;
    final salt = _randomToken(32);
    final hash = await _derive(password, salt, passwordIterations);
    try {
      final id = await db.insert('users', {
        'name': name.trim(),
        'email': _normalizedEmail(email),
        'password_hash': hash,
        'password_salt': salt,
        'password_iterations': passwordIterations,
        'created_at': _now.millisecondsSinceEpoch,
      });
      return Account(id: id, name: name.trim(), email: _normalizedEmail(email));
    } on DatabaseException catch (error) {
      if (error.isUniqueConstraintError()) {
        throw const AuthException('An account with this email already exists.');
      }
      rethrow;
    }
  });

  @override
  Future<Account> login(
    String email,
    String password, {
    required bool rememberMe,
  }) => _serialized(() async {
    if (AuthValidation.email(email) != null || password.isEmpty) {
      throw const AuthException('Invalid email or password.');
    }
    final db = await localDatabase.database;
    AuthException? failure;
    final account = await db.transaction<Account?>((txn) async {
      final rows = await txn.query(
        'users',
        where: 'email = ?',
        whereArgs: [_normalizedEmail(email)],
        limit: 1,
      );
      if (rows.isEmpty) {
        await _derive(
          password,
          base64UrlEncode(List<int>.filled(32, 0)),
          passwordIterations,
        );
        failure = const AuthException('Invalid email or password.');
        return null;
      }
      final row = rows.single;
      final deadline = row['lockout_until'] as int?;
      final now = _now.millisecondsSinceEpoch;
      if (deadline != null && deadline > now) {
        failure = AuthException(
          'Too many failed attempts. Try again after 15 minutes.',
          lockedUntil: DateTime.fromMillisecondsSinceEpoch(
            deadline,
            isUtc: true,
          ),
        );
        return null;
      }
      if (!await _matches(password, row)) {
        final previous = deadline != null && deadline <= now
            ? 0
            : row['failed_attempts']! as int;
        final attempts = previous + 1;
        final lockedUntil = attempts >= 3
            ? now + lockoutDuration.inMilliseconds
            : null;
        await txn.update(
          'users',
          {'failed_attempts': attempts, 'lockout_until': lockedUntil},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
        failure = AuthException(
          lockedUntil == null
              ? 'Invalid email or password.'
              : 'Too many failed attempts. Try again after 15 minutes.',
          lockedUntil: lockedUntil == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(lockedUntil, isUtc: true),
        );
        return null;
      }
      await txn.update(
        'users',
        {'failed_attempts': 0, 'lockout_until': null},
        where: 'id = ?',
        whereArgs: [row['id']],
      );
      return Account.fromMap(row);
    });
    // Throw after committing; throwing inside would roll back failed attempts.
    if (account == null) throw failure!;
    await _endSession();
    await _issueSession(account, rememberMe: rememberMe);
    return account;
  });

  Future<void> _issueSession(
    Account account, {
    required bool rememberMe,
  }) async {
    final db = await localDatabase.database;
    final token = _randomToken(32), now = _now;
    await db.delete(
      'sessions',
      where: 'expires_at <= ?',
      whereArgs: [now.millisecondsSinceEpoch],
    );
    await db.insert('sessions', {
      'token_hash': await _tokenHash(token),
      'owner_id': account.id,
      'created_at': now.millisecondsSinceEpoch,
      'expires_at': now
          .add(
            rememberMe ? rememberedSessionDuration : const Duration(hours: 12),
          )
          .millisecondsSinceEpoch,
    });
    if (rememberMe) {
      await _tokenStore.write(token);
    } else {
      await _tokenStore.delete();
    }
    _currentUser = account;
    _sessionToken = token;
    _rememberSession = rememberMe;
  }

  @override
  Future<Account?> restoreSession() => _serialized(() async {
    final token = await _tokenStore.read();
    if (token == null) return null;
    final db = await localDatabase.database;
    final hash = await _tokenHash(token);
    final rows = await db.rawQuery(
      '''SELECT users.* FROM users
      INNER JOIN sessions ON sessions.owner_id = users.id
      WHERE sessions.token_hash = ? AND sessions.expires_at > ? LIMIT 1''',
      [hash, _now.millisecondsSinceEpoch],
    );
    if (rows.isEmpty) {
      await db.delete('sessions', where: 'token_hash = ?', whereArgs: [hash]);
      await _tokenStore.delete();
      _currentUser = null;
      _sessionToken = null;
      return null;
    }
    _currentUser = Account.fromMap(rows.single);
    _sessionToken = token;
    _rememberSession = true;
    return _currentUser;
  });

  Future<void> _endSession() async {
    final token = _sessionToken ?? await _tokenStore.read();
    if (token != null) {
      final db = await localDatabase.database;
      await db.delete(
        'sessions',
        where: 'token_hash = ?',
        whereArgs: [await _tokenHash(token)],
      );
    }
    _currentUser = null;
    _sessionToken = null;
    _rememberSession = false;
    await _tokenStore.delete();
  }

  @override
  Future<void> logout() => _serialized(_endSession);
  Account _requireAccount() {
    final user = _currentUser;
    if (user == null) throw const AuthException('Please log in again.');
    return user;
  }

  @override
  Future<Account> updateProfile({
    required String name,
    required String email,
  }) => _serialized(() async {
    final account = _requireAccount();
    final validation = AuthValidation.name(name) ?? AuthValidation.email(email);
    if (validation != null) throw AuthException(validation);
    final db = await localDatabase.database;
    try {
      await db.update(
        'users',
        {'name': name.trim(), 'email': _normalizedEmail(email)},
        where: 'id = ?',
        whereArgs: [account.id],
      );
    } on DatabaseException catch (error) {
      if (error.isUniqueConstraintError()) {
        throw const AuthException('An account with this email already exists.');
      }
      rethrow;
    }
    return _currentUser = Account(
      id: account.id,
      name: name.trim(),
      email: _normalizedEmail(email),
    );
  });

  @override
  Future<void> changePassword(String newPassword) => _serialized(() async {
    final account = _requireAccount();
    final validation = AuthValidation.password(newPassword);
    if (validation != null) throw AuthException(validation);
    final db = await localDatabase.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'users',
        where: 'id = ?',
        whereArgs: [account.id],
      );
      if (rows.isEmpty) {
        throw const AuthException('Please sign in again.');
      }
      if (await _matches(newPassword, rows.single)) {
        throw const AuthException('Choose a different new password.');
      }
      final salt = _randomToken(32);
      await txn.update(
        'users',
        {
          'password_hash': await _derive(newPassword, salt, passwordIterations),
          'password_salt': salt,
          'password_iterations': passwordIterations,
          'failed_attempts': 0,
          'lockout_until': null,
        },
        where: 'id = ?',
        whereArgs: [account.id],
      );
      await txn.delete(
        'sessions',
        where: 'owner_id = ?',
        whereArgs: [account.id],
      );
    });
    await _issueSession(account, rememberMe: _rememberSession);
  });

  @override
  Future<void> deleteAccount() => _serialized(() async {
    final account = _requireAccount();
    final db = await localDatabase.database;
    await db.transaction((txn) async {
      // Foreign keys atomically cascade all account-owned local records.
      await txn.delete('users', where: 'id = ?', whereArgs: [account.id]);
    });
    _currentUser = null;
    _sessionToken = null;
    _rememberSession = false;
    await _tokenStore.delete();
  });
}
