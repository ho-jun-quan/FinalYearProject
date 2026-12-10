import 'dart:async';
import 'dart:convert';

import 'auth_repository.dart';
import 'supabase_account_api.dart';
import 'supabase_account_cache.dart';
import 'remote_account_session.dart';

class _CloudSession {
  _CloudSession({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    required this.user,
  });
  factory _CloudSession.fromJson(Map<String, Object?> json) {
    final access = json['access_token'];
    final refresh = json['refresh_token'];
    final expires = json['expires_at'];
    final user = json['user'];
    if (access is! String ||
        access.isEmpty ||
        refresh is! String ||
        refresh.isEmpty ||
        expires is! num ||
        user is! Map<String, dynamic>) {
      throw const FormatException('Invalid session response');
    }
    _subject(user);
    return _CloudSession(
      accessToken: access,
      refreshToken: refresh,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(
        expires.toInt() * 1000,
        isUtc: true,
      ),
      user: user,
    );
  }
  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final Map<String, Object?> user;
  String get subject => _subject(user);
  Map<String, Object?> toJson() {
    final metadata = user['user_metadata'];
    final name = metadata is Map ? metadata['name'] : null;
    final phone = metadata is Map ? metadata['phone'] : null;
    return {
      'access_token': accessToken,
      'refresh_token': refreshToken,
      'expires_at': expiresAt.millisecondsSinceEpoch ~/ 1000,
      // Persist only the documented account fields. Unexpected provider metadata
      // (including activation tokens) must not enter remembered-session storage.
      'user': {
        'id': subject,
        'email': user['email'],
        'user_metadata': {
          'name': name is String ? name : 'CarCare owner',
          if (phone is String) 'phone': phone,
        },
        for (final key in const [
          'status',
          'accountState',
          'account_state',
          'emailVerificationState',
          'email_verification_state',
        ])
          if (user.containsKey(key)) key: user[key],
      },
    };
  }
}

String _subject(Map<String, Object?> user) {
  final id = user['id'];
  if (id is! String ||
      !RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
      ).hasMatch(id)) {
    throw const FormatException('Invalid account identity');
  }
  return id;
}

/// Supabase owns account credentials. SQLite holds an isolated local owner/cache,
/// while remembered refresh tokens are kept only in OS secure storage.
class SupabaseAuthRepository
    implements
        AuthRepository,
        RemoteAccountRepository,
        EmailVerificationRepository,
        RemoteAccountSession,
        RemoteContactProfile,
        AccountServiceAvailability,
        AccountSessionLifecycle {
  SupabaseAuthRepository({
    required SupabaseAccountApi api,
    required this.cache,
    SessionTokenStore? sessionStore,
    SessionTokenStore? deletionStore,
    DateTime Function()? clock,
    bool Function()? isOnline,
    this.autoRefresh = true,
  }) : _api = api,
       _sessionStore =
           sessionStore ??
           SecureSessionTokenStore(
             key:
                 'carcare.supabase.session.v1.${base64Url.encode(utf8.encode(api.issuer))}',
           ),
       _deletionStore =
           deletionStore ??
           SecureSessionTokenStore(
             key:
                 'carcare.supabase.deletion.v1.${base64Url.encode(utf8.encode(api.issuer))}',
           ),
       _clock = clock ?? DateTime.now,
       _isOnline = isOnline ?? (() => true);

  final SupabaseAccountApi _api;
  final SupabaseAccountCache cache;
  final SessionTokenStore _sessionStore;
  final SessionTokenStore _deletionStore;
  final DateTime Function() _clock;
  final bool Function() _isOnline;
  final bool autoRefresh;
  final _invalidated = StreamController<void>.broadcast();
  final _availability = StreamController<void>.broadcast();
  Future<void> _operations = Future<void>.value();
  Future<void>? _closing;
  _CloudSession? _session;
  Account? _currentUser;
  DateTime? _rememberUntil;
  Timer? _timer;
  bool _disposed = false;
  bool _offline = false;
  bool _needsValidation = false;
  DateTime get _now => _clock().toUtc();

  @override
  bool get isRemote => true;
  @override
  bool get isOffline => _offline;
  @override
  Stream<void> get onAvailabilityChanged => _availability.stream;

  void _setOffline(bool value) {
    if (_disposed || _offline == value) return;
    _offline = value;
    _availability.add(null);
  }

  void _requireOnline() {
    if (!_isOnline()) {
      _needsValidation = true;
      _setOffline(true);
      throw const AccountServiceUnavailableException(
        'You are offline. Reconnect to use account and workshop services. Your saved data is still available.',
      );
    }
  }

  Future<Map<String, Object?>> _withAvailability(
    Future<Map<String, Object?>> Function() request,
  ) async {
    _requireOnline();
    try {
      final data = await request();
      _ensureOpen();
      _setOffline(false);
      return data;
    } on AccountServiceUnavailableException {
      _needsValidation = true;
      _setOffline(true);
      rethrow;
    } on SupabaseAccountApiException {
      // A business/auth rejection still proves that the service is reachable.
      // It does not count as successful validation of a cached session.
      _setOffline(false);
      rethrow;
    }
  }

  Future<Map<String, Object?>> _call(
    String action,
    Map<String, Object?> values, {
    String? accessToken,
  }) => _withAvailability(
    () => _api.call(action, values, accessToken: accessToken),
  );

  @override
  Future<void> revalidateSession() => _serialized(() async {
    if (_session != null) await _freshSession(validate: true);
  });
  @override
  int? get currentOwnerId => _currentUser?.id;
  @override
  Future<Map<String, Object?>> invokeFunction(
    String functionName,
    String action,
    Map<String, Object?> values, {
    required int ownerId,
  }) => _serialized(() async {
    if (_currentUser?.id != ownerId) {
      throw const AuthException('Your account session changed.');
    }
    final session = await _freshSession();
    final api = _api;
    if (api is! SupabaseFunctionApi) {
      throw const AuthException('Workshop connection is unavailable.');
    }
    try {
      final result = await _withAvailability(
        () => (api as SupabaseFunctionApi).callFunction(
          functionName,
          action,
          values,
          accessToken: session.accessToken,
        ),
      );
      _ensureOpen();
      if (_currentUser?.id != ownerId) {
        throw const AuthException('Your account session changed.');
      }
      return result;
    } on SupabaseAccountApiException catch (error) {
      if (error.invalidSession) await _forget(notify: true);
      rethrow;
    }
  });
  @override
  Account? get currentUser => _currentUser;

  @override
  Stream<void> get onSessionInvalidated => _invalidated.stream;
  @override
  Future<void> get settledFuture => _closing ?? _operations;

  void _ensureOpen() {
    if (_disposed) throw StateError('Account repository is closed.');
  }

  Future<T> _serialized<T>(Future<T> Function() operation) {
    if (_disposed) {
      return Future<T>.error(StateError('Account repository is closed.'));
    }
    final result = Completer<T>();
    _operations = _operations.then((_) async {
      try {
        _ensureOpen();
        result.complete(await operation());
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    return result.future;
  }

  void _signedOutOnly() {
    if (_currentUser != null) {
      throw const AuthException('Sign out before using another account.');
    }
  }

  static String _email(String email) {
    final error = AuthValidation.email(email);
    if (error != null) throw AuthException(error);
    return email.trim().toLowerCase();
  }

  Map<String, Object?> _object(Map<String, Object?> data, String key) {
    final value = data[key];
    if (value is! Map<String, dynamic>) {
      throw const AuthException(
        'The account service returned an invalid response. Please try again.',
      );
    }
    return value;
  }

  static bool _requiresVerification(Map<String, Object?> data) =>
      data['verificationRequired'] == true ||
      data['status'] == 'pending_verification' ||
      data['accountState'] == 'pending_verification' ||
      data['account_state'] == 'pending_verification' ||
      data['emailVerificationState'] == 'pending' ||
      data['email_verification_state'] == 'pending' ||
      data['emailVerificationState'] == 'legacy' ||
      data['email_verification_state'] == 'legacy';

  void _requireActivated(
    Map<String, Object?> data, [
    Map<String, Object?>? sessionUser,
  ]) {
    final user = data['user'];
    final sources = [
      data,
      if (user is Map<String, Object?>) user,
      ?sessionUser,
    ];
    // Verification must never override an administrative suspension/disablement.
    for (final source in sources) {
      final state = source['accountState'] ?? source['account_state'];
      final status = source['status'];
      if (state == 'inactive' ||
          state == 'suspended' ||
          status is num && status != 1 && state != 'pending_verification') {
        throw const SupabaseAccountApiException(
          'Your account is inactive. Contact the administrator.',
          code: 'account_inactive',
          status: 403,
        );
      }
    }
    if (sources.any(_requiresVerification)) {
      throw const EmailVerificationRequiredException();
    }
    for (final source in sources) {
      for (final key in const ['accountState', 'account_state']) {
        if (source.containsKey(key) && source[key] != 'active') {
          throw const SupabaseAccountApiException(
            'The account service returned an invalid account state. Please sign in again.',
            code: 'invalid_session',
            status: 401,
          );
        }
      }
      for (final key in const [
        'emailVerificationState',
        'email_verification_state',
      ]) {
        if (source.containsKey(key) && source[key] != 'verified') {
          throw const EmailVerificationRequiredException();
        }
      }
      if (source.containsKey('status') && source['status'] != 1) {
        throw const SupabaseAccountApiException(
          'The account service returned an invalid account state. Please sign in again.',
          code: 'invalid_session',
          status: 401,
        );
      }
    }
  }

  Future<Account> _cacheUser(Map<String, Object?> user) async {
    _ensureOpen();
    final subject = _subject(user);
    final email = user['email'];
    final metadata = user['user_metadata'];
    final name = metadata is Map ? metadata['name'] : null;
    if (email is! String || AuthValidation.email(email) != null) {
      throw const AuthException(
        'The account service returned invalid details.',
      );
    }
    final account = await cache.save(
      issuer: _api.issuer,
      subject: subject,
      name: name is String && AuthValidation.name(name) == null
          ? name.trim()
          : 'CarCare owner',
      email: email,
      phone: metadata is Map ? metadata['phone'] as String? : null,
      status: (user['status'] as num?)?.toInt() ?? 1,
    );
    _ensureOpen();
    return account;
  }

  Future<void> _persist(_CloudSession session, DateTime? rememberUntil) async {
    if (rememberUntil == null) {
      await _sessionStore.delete();
    } else {
      await _sessionStore.write(
        jsonEncode({
          'issuer': _api.issuer,
          'remember_until': rememberUntil.toIso8601String(),
          'session': session.toJson(),
        }),
      );
    }
  }

  Future<Account> _accept(
    Map<String, Object?> response, {
    required DateTime? rememberUntil,
    String? expectedSubject,
  }) async {
    _ensureOpen();
    late final _CloudSession session;
    try {
      session = _CloudSession.fromJson(_object(response, 'session'));
    } on FormatException {
      await _forget(notify: true);
      throw const AuthException(
        'The account service returned an invalid session.',
      );
    } on AuthException {
      await _forget(notify: true);
      rethrow;
    }
    if (expectedSubject != null && session.subject != expectedSubject) {
      await _forget(notify: true);
      throw const AuthException('The account session changed. Sign in again.');
    }
    if (!session.expiresAt.isAfter(_now)) {
      await _forget(notify: true);
      throw const AuthException(
        'The account service returned an expired session.',
      );
    }
    try {
      _requireActivated(response, session.user);
    } on AuthException {
      await _forget(notify: true);
      rethrow;
    }
    final account = await _cacheUser(session.user);
    _ensureOpen();
    await _persist(session, rememberUntil);
    _ensureOpen();
    _session = session;
    _currentUser = account;
    _rememberUntil = rememberUntil;
    _needsValidation = false;
    _setOffline(false);
    _startTimer();
    return account;
  }

  void _startTimer() {
    if (_disposed || !autoRefresh || _timer != null) return;
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      unawaited(
        _serialized(() async {
          if (_session != null) await _freshSession(validate: true);
        }).catchError((Object _) {
          // Network failure does not erase remembered credentials. A definite
          // Auth rejection invalidates the identity inside _freshSession.
        }),
      );
    });
  }

  Future<void> _forget({required bool notify}) async {
    final hadUser = _currentUser != null;
    _timer?.cancel();
    _timer = null;
    _session = null;
    _currentUser = null;
    _rememberUntil = null;
    _needsValidation = false;
    try {
      await _sessionStore.delete();
    } finally {
      if (notify && hadUser && !_disposed) _invalidated.add(null);
    }
  }

  Future<_CloudSession> _freshSession({bool validate = false}) async {
    final session = _session;
    if (session == null) {
      throw const AuthException('Please sign in again.');
    }
    if (_rememberUntil != null && !_rememberUntil!.isAfter(_now)) {
      await _forget(notify: true);
      throw const AuthException(
        'Your remembered session has expired. Sign in again.',
      );
    }
    try {
      _requireOnline();
      validate = validate || _needsValidation;
      if (!session.expiresAt.isAfter(_now.add(const Duration(minutes: 1)))) {
        final data = await _call('refresh', {
          'refresh_token': session.refreshToken,
        });
        await _accept(
          data,
          rememberUntil: _rememberUntil,
          expectedSubject: session.subject,
        );
      } else if (validate) {
        final data = await _call(
          'account',
          {},
          accessToken: session.accessToken,
        );
        final user = _object(data, 'user');
        try {
          _requireActivated(data);
        } on EmailVerificationRequiredException {
          await _forget(notify: true);
          rethrow;
        }
        if (_subject(user) != session.subject) {
          await _forget(notify: true);
          throw const AuthException(
            'The account session changed. Sign in again.',
          );
        }
        _currentUser = await _cacheUser(user);
        _needsValidation = false;
      }
      return _session!;
    } on SupabaseAccountApiException catch (error) {
      if (error.invalidSession) await _forget(notify: true);
      rethrow;
    }
  }

  Future<Map<String, Object?>> _authenticated(
    String action,
    Map<String, Object?> values,
  ) async {
    final session = await _freshSession();
    try {
      return await _call(action, values, accessToken: session.accessToken);
    } on SupabaseAccountApiException catch (error) {
      if (error.invalidSession) await _forget(notify: true);
      rethrow;
    }
  }

  @override
  Future<Account> register({
    required String name,
    required String email,
    required String password,
  }) async {
    final result = await registerWithVerification(
      name: name,
      email: email,
      password: password,
    );
    if (result.verificationRequired) {
      throw const EmailVerificationRequiredException();
    }
    return result.account!;
  }

  @override
  Future<AccountRegistrationResult> registerWithVerification({
    required String name,
    required String email,
    required String password,
  }) => _serialized(() async {
    _signedOutOnly();
    final error =
        AuthValidation.name(name) ?? AuthValidation.password(password);
    await _retryPendingDeletion();
    if (error != null) throw AuthException(error);
    final address = _email(email);
    final data = await _call('register', {
      'name': name.trim(),
      'email': address,
      'password': password,
    });
    final user = data['user'];
    if (!_requiresVerification(data) &&
        !(user is Map<String, Object?> && _requiresVerification(user))) {
      final created = _object(data, 'user');
      final subject = _subject(created);
      _requireActivated(data);
      // Older deployments return only the created user. Open the workspace
      // only after the normal login endpoint approves that exact identity.
      final signedIn = data.containsKey('session')
          ? data
          : await _call('login', {'email': address, 'password': password});
      final account = await _accept(
        signedIn,
        rememberUntil: null,
        expectedSubject: subject,
      );
      return AccountRegistrationResult(
        email: account.email,
        verificationRequired: false,
        account: account,
      );
    }
    final delivery = data['verificationEmailSent'];
    final deliveryCode = data['verificationErrorCode'];
    return AccountRegistrationResult(
      email: address,
      verificationRequired: true,
      verificationEmailSent: delivery is bool ? delivery : null,
      verificationErrorCode:
          const {
            'EMAIL_DELIVERY_FAILED',
            'RESEND_RATE_LIMITED',
            'VERIFICATION_UNAVAILABLE',
          }.contains(deliveryCode)
          ? deliveryCode as String
          : null,
    );
  });

  @override
  Future<void> resendEmailVerification(String email) => _serialized(() async {
    _signedOutOnly();
    await _call('resend_verification', {'email': _email(email)});
  });

  @override
  Future<Account> login(
    String email,
    String password, {
    required bool rememberMe,
  }) => _serialized(() async {
    _signedOutOnly();
    if (AuthValidation.email(email) != null || password.isEmpty) {
      throw const AuthException('Invalid email or password.');
    }
    await _retryPendingDeletion();
    final data = await _call('login', {
      'email': _email(email),
      'password': password,
    });
    return _accept(
      data,
      rememberUntil: rememberMe ? _now.add(const Duration(days: 30)) : null,
    );
  });

  @override
  Future<Account?> restoreSession() => _serialized(() async {
    await _retryPendingDeletion();
    if (_session != null) {
      try {
        await _freshSession(validate: true);
      } on AccountServiceUnavailableException {
        // An unavailable service does not end an already established identity.
      }
      return _currentUser;
    }
    final stored = await _sessionStore.read();
    if (stored == null) return null;
    late final _CloudSession previous;
    late final DateTime deadline;
    try {
      final data = jsonDecode(stored) as Map<String, dynamic>;
      if (data['issuer'] != _api.issuer) throw const FormatException();
      deadline = DateTime.parse(data['remember_until'] as String);
      previous = _CloudSession.fromJson(
        data['session'] as Map<String, dynamic>,
      );
      _requireActivated(previous.user);
      if (!deadline.isAfter(_now)) throw const FormatException();
    } on AuthException {
      await _forget(notify: false);
      return null;
    } on FormatException {
      await _forget(notify: false);
      return null;
    } on TypeError {
      await _forget(notify: false);
      return null;
    }
    late final Map<String, Object?> response;
    try {
      response = await _call('refresh', {
        'refresh_token': previous.refreshToken,
      });
    } on AccountServiceUnavailableException {
      // Reopen only an existing verified owner matched by project and UUID.
      // Expired access tokens allow local access only, never a cloud request.
      final account = await cache.find(_api.issuer, previous.subject);
      _ensureOpen();
      if (account == null || account.status != 1) {
        await _forget(notify: false);
        return null;
      }
      _session = previous;
      _currentUser = account;
      _rememberUntil = deadline;
      _setOffline(true);
      _startTimer();
      return account;
    } on SupabaseAccountApiException catch (error) {
      if (!error.invalidSession) rethrow;
      await _forget(notify: false);
      return null;
    }
    // Invalid server responses and local storage failures must not activate the
    // offline fallback. Only a typed availability failure above permits it.
    return _accept(
      response,
      rememberUntil: deadline,
      expectedSubject: previous.subject,
    );
  });

  @override
  Future<Account> updateProfile({
    required String name,
    required String email,
  }) => _updateProfile(name: name, email: email);

  @override
  Future<Account> updateContactProfile({
    required String name,
    required String email,
    String? phone,
  }) => _updateProfile(
    name: name,
    email: email,
    phone: phone,
    includePhone: true,
  );

  Future<Account> _updateProfile({
    required String name,
    required String email,
    String? phone,
    bool includePhone = false,
  }) => _serialized(() async {
    final error = AuthValidation.name(name);
    if (error != null) throw AuthException(error);
    final subject = (await _freshSession()).subject;
    final data = await _authenticated('update_profile', {
      'name': name.trim(),
      'email': _email(email),
      if (includePhone)
        'phone': phone?.trim().isEmpty == true ? null : phone?.trim(),
    });
    try {
      _requireActivated(data);
    } on AuthException {
      await _forget(notify: true);
      rethrow;
    }
    final user = _object(data, 'user');
    if (_subject(user) != subject) {
      await _forget(notify: true);
      throw const AuthException('The account session changed. Sign in again.');
    }
    final account = await _cacheUser(user);
    final old = _session!;
    final updated = _CloudSession(
      accessToken: old.accessToken,
      refreshToken: old.refreshToken,
      expiresAt: old.expiresAt,
      user: user,
    );
    await _persist(updated, _rememberUntil);
    _ensureOpen();
    _session = updated;
    return _currentUser = account;
  });

  @override
  Future<void> changePassword(String newPassword) => _serialized(() async {
    final error = AuthValidation.password(newPassword);
    if (error != null) throw AuthException(error);
    final subject = (await _freshSession()).subject;
    final data = await _authenticated('change_password', {
      'new_password': newPassword,
    });
    await _accept(
      data,
      rememberUntil: _rememberUntil,
      expectedSubject: subject,
    );
  });

  @override
  Future<void> deleteAccount() => _serialized(() async {
    // Never overwrite an earlier account's confirmed-deletion cleanup marker.
    await _retryPendingDeletion();
    final subject = (await _freshSession()).subject;
    _requireOk(await _authenticated('delete_account', {}));
    try {
      // A failed remote deletion never deletes the local owner or its records.
      // A confirmed remote deletion is retried on startup if SQLite cleanup
      // fails. Keep this marker separate from the session that is being erased.
      var cleanupRecorded = false;
      try {
        await _deletionStore.write(
          jsonEncode({'issuer': _api.issuer, 'subject': subject}),
        );
        cleanupRecorded = true;
      } catch (_) {
        // Still attempt scoped erasure if secure storage is temporarily broken.
      }
      try {
        await cache.delete(_api.issuer, subject);
      } catch (_) {
        throw AuthException(
          cleanupRecorded
              ? 'Your account was deleted from Supabase. Restart CarCare to retry erasing its local data.'
              : 'Your account was deleted from Supabase, but device storage failed while erasing local data. Contact the app administrator.',
        );
      }
      await _deletionStore.delete();
    } finally {
      await _forget(notify: true);
    }
  });

  Future<void> _retryPendingDeletion() async {
    final stored = await _deletionStore.read();
    if (stored == null) return;
    try {
      final data = jsonDecode(stored) as Map<String, dynamic>;
      if (data['issuer'] != _api.issuer) throw const FormatException();
      final subject = _subject({'id': data['subject']});
      await cache.delete(_api.issuer, subject);
      await _deletionStore.delete();
    } on FormatException {
      throw const AuthException(
        'Local account cleanup information is invalid. Contact the app administrator.',
      );
    } on TypeError {
      throw const AuthException(
        'Local account cleanup information is invalid. Contact the app administrator.',
      );
    }
  }

  @override
  Future<void> logout() => _serialized(() async {
    try {
      if (_session != null) await _authenticated('logout', {});
    } on AuthException {
      // Signing out must still remove device credentials while offline. A
      // failed network request cannot promise server-side session revocation.
    } finally {
      await _forget(notify: false);
    }
  });

  @override
  Future<void> requestPasswordRecovery(String email) => _serialized(() async {
    _signedOutOnly();
    _requireOk(await _call('recover', {'email': _email(email)}));
  });

  @override
  Future<void> resetPasswordWithCode({
    required String email,
    required String token,
    required String newPassword,
  }) => _serialized(() async {
    _signedOutOnly();
    final error = AuthValidation.password(newPassword);
    if (error != null) throw AuthException(error);
    if (!RegExp(r'^\d{6,10}$').hasMatch(token.trim())) {
      throw const AuthException('Enter the recovery code from your email.');
    }
    _requireOk(
      await _call('reset_password', {
        'email': _email(email),
        'token': token.trim(),
        'new_password': newPassword,
      }),
    );
    // The temporary recovery session exists only inside the server function.
    await _sessionStore.delete();
  });

  static void _requireOk(Map<String, Object?> data) {
    if (data['ok'] != true) {
      throw const AuthException(
        'The account service did not confirm this operation. Please try again.',
      );
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _closing = _operations.then((_) async {
      try {
        _api.close();
      } finally {
        await _invalidated.close();
        await _availability.close();
      }
    });
    unawaited(_closing);
  }
}
