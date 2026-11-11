import 'dart:convert';
import 'dart:async';

import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/core/storage/record_store.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/auth/supabase_account_api.dart';
import 'package:carcare_mobileapp/features/auth/supabase_account_cache.dart';
import 'package:carcare_mobileapp/features/auth/supabase_auth_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _subject = 'a50c7f96-8db8-44c3-81eb-5d2130e254cb';
const _otherSubject = '8c5ae88b-6f77-4857-8810-d610c203f3ee';
const _password = 'Carcare!2026';
const _issuer = 'https://project-a.supabase.co';

class _Api implements SupabaseAccountApi, SupabaseFunctionApi {
  _Api(this.handler);
  Future<Map<String, Object?>> Function(
    String action,
    Map<String, Object?> values,
    String? token,
  )
  handler;
  final requests =
      <({String action, Map<String, Object?> values, String? token})>[];
  @override
  String get issuer => _issuer;
  @override
  Future<Map<String, Object?>> call(
    String action,
    Map<String, Object?> values, {
    String? accessToken,
  }) async {
    requests.add((action: action, values: values, token: accessToken));
    return handler(action, values, accessToken);
  }

  @override
  void close() {}
  @override
  Future<Map<String, Object?>> callFunction(
    String name,
    String action,
    Map<String, Object?> values, {
    required String accessToken,
  }) {
    expect(name, 'client-bookings');
    return call(action, values, accessToken: accessToken);
  }
}

class _FailingCache extends SupabaseAccountCache {
  _FailingCache(super.database);
  bool failDeletion = true;
  @override
  Future<void> delete(String issuer, String subject) async {
    if (failDeletion) throw StateError('SQLite temporarily unavailable.');
    await super.delete(issuer, subject);
  }
}

Map<String, Object?> _user({
  String subject = _subject,
  String email = 'owner@example.com',
  String name = 'Vehicle Owner',
}) => {
  'id': subject,
  'email': email,
  'user_metadata': {'name': name},
};

Map<String, Object?> _response(
  DateTime now, {
  String subject = _subject,
  String refresh = 'refresh-one',
  String email = 'owner@example.com',
}) => {
  'session': {
    'access_token': 'access-one',
    'refresh_token': refresh,
    'expires_at':
        now.add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000,
    'user': _user(subject: subject, email: email),
  },
};

void main() {
  sqfliteFfiInit();
  late LocalDatabase database;
  late SupabaseAccountCache cache;
  late MemorySessionTokenStore tokens;
  late MemorySessionTokenStore deletions;
  late _Api api;
  late SupabaseAuthRepository auth;
  late DateTime now;
  final instances = <SupabaseAuthRepository>[];

  SupabaseAuthRepository repository({
    SupabaseAccountCache? accountCache,
    bool Function()? isOnline,
  }) {
    final value = SupabaseAuthRepository(
      api: api,
      cache: accountCache ?? cache,
      sessionStore: tokens,
      deletionStore: deletions,
      clock: () => now,
      isOnline: isOnline,
      autoRefresh: false,
    );
    instances.add(value);
    return value;
  }

  setUp(() {
    now = DateTime.utc(2026, 11, 8, 10);
    database = LocalDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    cache = SupabaseAccountCache(database);
    tokens = MemorySessionTokenStore();
    deletions = MemorySessionTokenStore();
    api = _Api((action, values, token) async => _response(now));
    auth = repository();
  });
  tearDown(() async {
    for (final value in instances) {
      value.dispose();
    }
    instances.clear();
    await database.close();
  });

  test(
    'registers remotely without signing in or storing credentials in SQLite',
    () async {
      api.handler = (action, values, token) async => {'user': _user()};
      final account = await auth.register(
        name: 'Vehicle Owner',
        email: ' OWNER@EXAMPLE.COM ',
        password: _password,
      );
      expect(account.email, 'owner@example.com');
      expect(auth.currentUser, isNull);
      expect(tokens.token, isNull);
      expect(api.requests.single.action, 'register');
      expect(api.requests.single.values['email'], 'owner@example.com');
      final db = await database.database;
      final contents = jsonEncode({
        'users': await db.query('users'),
        'identities': await db.query('remote_identities'),
        'sessions': await db.query('sessions'),
      });
      expect(contents, isNot(contains(_password)));
      expect(contents, isNot(contains('refresh-one')));
    },
  );

  test('authenticated booking function checks local ownership and forwards only the active token', () async {
    await auth.login('owner@example.com', _password, rememberMe: false);
    await expectLater(
      auth.invokeFunction('client-bookings', 'list', {}, ownerId: 999),
      throwsA(isA<AuthException>()),
    );
    api.handler = (action, values, token) async {
      expect(action, 'list');
      expect(token, 'access-one');
      return {'bookings': []};
    };
    expect(
      await auth.invokeFunction(
        'client-bookings',
        'list',
        {},
        ownerId: auth.currentUser!.id,
      ),
      {'bookings': []},
    );
  });

  test('contact phone is updated through the account API and retained in its isolated cache', () async {
    final owner = await auth.login(
      'owner@example.com',
      _password,
      rememberMe: true,
    );
    api.handler = (action, values, token) async {
      expect(values['phone'], '+60123456789');
      return {
        'user': {
          ..._user(),
          'user_metadata': {'name': 'Vehicle Owner', 'phone': '+60123456789'},
          'status': 1,
        },
      };
    };
    final changed = await auth.updateContactProfile(
      name: 'Vehicle Owner',
      email: 'owner@example.com',
      phone: '+60123456789',
    );
    expect(changed.id, owner.id);
    expect(changed.phone, '+60123456789');
    expect((await cache.find(_issuer, _subject))?.phone, '+60123456789');
  });

  test('non-remembered login cannot be restored by another process', () async {
    await auth.login('owner@example.com', _password, rememberMe: false);
    expect(auth.currentUser, isNotNull);
    expect(tokens.token, isNull);
    expect(await repository().restoreSession(), isNull);
  });

  test(
    'confirmed deletion retries failed scoped cache erasure on startup',
    () async {
      final unreliable = _FailingCache(database);
      auth = repository(accountCache: unreliable);
      final account = await auth.login(
        'owner@example.com',
        _password,
        rememberMe: true,
      );
      final records = SqliteRecordStore(database);
      await records.put(account.id, 'vehicle', 'mine', {'model': 'Mine'});
      api.handler = (action, values, token) async => {'ok': true};
      await expectLater(
        auth.deleteAccount(_password),
        throwsA(
          isA<AuthException>().having(
            (error) => error.message,
            'cleanup status',
            contains('Restart CarCare'),
          ),
        ),
      );
      expect(auth.currentUser, isNull);
      expect(tokens.token, isNull);
      expect(deletions.token, contains(_subject));
      final calls = api.requests.length;
      await expectLater(
        auth.login('other@example.com', _password, rememberMe: false),
        throwsStateError,
      );
      expect(api.requests.length, calls);
      expect(deletions.token, contains(_subject));
      unreliable.failDeletion = false;
      expect(
        await repository(accountCache: unreliable).restoreSession(),
        isNull,
      );
      expect(deletions.token, isNull);
      expect(await records.list(account.id, 'vehicle'), isEmpty);
      expect(await cache.find(_issuer, _subject), isNull);
    },
  );

  test(
    'disposing during login drains work without publishing a user or timer',
    () async {
      final started = Completer<void>();
      final response = Completer<Map<String, Object?>>();
      api.handler = (action, values, token) async {
        started.complete();
        return response.future;
      };
      final login = auth.login(
        'owner@example.com',
        _password,
        rememberMe: true,
      );
      final result = expectLater(login, throwsStateError);
      await started.future;
      auth.dispose();
      response.complete(_response(now));
      await result;
      await auth.settledFuture;
      expect(auth.currentUser, isNull);
      expect(tokens.token, isNull);
    },
  );

  test(
    'remembered session revalidates remotely and rotates refresh token',
    () async {
      final account = await auth.login(
        'owner@example.com',
        _password,
        rememberMe: true,
      );
      api.handler = (action, values, token) async {
        expect(action, 'refresh');
        expect(values['refresh_token'], 'refresh-one');
        expect(token, isNull);
        return _response(now, refresh: 'refresh-two');
      };
      final restored = await repository().restoreSession();
      expect(restored?.id, account.id);
      expect(tokens.token, contains('refresh-two'));
      expect(tokens.token, isNot(contains(_password)));
      expect(await (await database.database).query('sessions'), isEmpty);
    },
  );

  test('30-day deadline is not extended by rotating an access token', () async {
    await auth.login('owner@example.com', _password, rememberMe: true);
    now = now.add(const Duration(days: 29));
    final restarted = repository();
    expect(await restarted.restoreSession(), isNotNull);
    now = now.add(const Duration(days: 1, seconds: 1));
    final requestCount = api.requests.length;
    expect(await repository().restoreSession(), isNull);
    expect(tokens.token, isNull);
    expect(api.requests.length, requestCount);
  });

  test(
    'network errors restore cached access; revoked refresh clears it',
    () async {
      final account = await auth.login(
        'owner@example.com',
        _password,
        rememberMe: true,
      );
      final stored = tokens.token;
      api.handler = (action, values, token) async =>
          throw const AccountServiceUnavailableException(
            'Connection unavailable.',
          );
      final restarted = repository();
      expect((await restarted.restoreSession())?.id, account.id);
      expect(restarted.currentUser?.id, account.id);
      expect(restarted.isOffline, isTrue);
      expect(tokens.token, stored);
      api.handler = (action, values, token) async =>
          throw const SupabaseAccountApiException(
            'Session expired.',
            code: 'invalid_session',
            status: 401,
          );
      expect(await repository().restoreSession(), isNull);
      expect(tokens.token, isNull);
    },
  );

  test(
    'checker offline restores remembered owner without network requests',
    () async {
      final account = await auth.login(
        'owner@example.com',
        _password,
        rememberMe: true,
      );
      final records = SqliteRecordStore(database);
      await records.put(account.id, 'vehicle', 'mine', {
        'model': 'Saved vehicle',
      });
      final stored = tokens.token;
      now = now.add(const Duration(days: 2)); // Cloud access token has expired.
      final restarted = repository(isOnline: () => false);
      final calls = api.requests.length;
      expect((await restarted.restoreSession())?.id, account.id);
      expect(restarted.isOffline, isTrue);
      expect(tokens.token, stored);
      expect(api.requests.length, calls);
      expect(
        (await records.list(account.id, 'vehicle')).single['model'],
        'Saved vehicle',
      );
      await expectLater(
        restarted.invokeFunction(
          'client-bookings',
          'list',
          {},
          ownerId: account.id,
        ),
        throwsA(isA<AccountServiceUnavailableException>()),
      );
      await expectLater(
        restarted.updateProfile(name: 'New Name', email: account.email),
        throwsA(isA<AccountServiceUnavailableException>()),
      );
      expect(api.requests.length, calls);
      expect(restarted.currentUser?.id, account.id);
    },
  );

  test('expired remembered deadline cannot reopen an owner offline', () async {
    await auth.login('owner@example.com', _password, rememberMe: true);
    now = now.add(const Duration(days: 30, seconds: 1));
    final restarted = repository(isOnline: () => false);
    final calls = api.requests.length;
    expect(await restarted.restoreSession(), isNull);
    expect(tokens.token, isNull);
    expect(api.requests.length, calls);
  });

  test('offline restore does not create a missing cached owner', () async {
    await auth.login('owner@example.com', _password, rememberMe: true);
    await cache.delete(_issuer, _subject);
    final restarted = repository(isOnline: () => false);
    expect(await restarted.restoreSession(), isNull);
    expect(restarted.currentUser, isNull);
    expect(await cache.find(_issuer, _subject), isNull);
  });

  test('offline restore rejects a cached inactive account', () async {
    await auth.login('owner@example.com', _password, rememberMe: true);
    await cache.save(
      issuer: _issuer,
      subject: _subject,
      name: 'Vehicle Owner',
      email: 'owner@example.com',
      status: 0,
    );
    expect(await repository(isOnline: () => false).restoreSession(), isNull);
    expect(tokens.token, isNull);
  });

  test(
    'first sign-in and registration require internet and create no owner',
    () async {
      final offline = repository(isOnline: () => false);
      expect(await offline.restoreSession(), isNull);
      await expectLater(
        offline.login('owner@example.com', _password, rememberMe: true),
        throwsA(isA<AccountServiceUnavailableException>()),
      );
      await expectLater(
        offline.register(
          name: 'Vehicle Owner',
          email: 'owner@example.com',
          password: _password,
        ),
        throwsA(isA<AccountServiceUnavailableException>()),
      );
      expect(api.requests, isEmpty);
      expect(offline.currentUser, isNull);
      expect(tokens.token, isNull);
      expect(await cache.find(_issuer, _subject), isNull);
    },
  );

  test(
    'non-remembered running session retains local access during an outage',
    () async {
      var online = true;
      final running = repository(isOnline: () => online);
      final owner = await running.login(
        'owner@example.com',
        _password,
        rememberMe: false,
      );
      online = false;
      now = now.add(const Duration(hours: 2));
      final calls = api.requests.length;
      expect((await running.restoreSession())?.id, owner.id);
      expect(running.isOffline, isTrue);
      expect(api.requests.length, calls);
      expect(tokens.token, isNull);
      expect(await repository(isOnline: () => false).restoreSession(), isNull);
    },
  );

  test(
    'reconnection refreshes expired token before sending a cloud request',
    () async {
      final owner = await auth.login(
        'owner@example.com',
        _password,
        rememberMe: true,
      );
      var online = false;
      now = now.add(const Duration(hours: 2));
      final restarted = repository(isOnline: () => online);
      await restarted.restoreSession();
      online = true;
      api.requests.clear();
      api.handler = (action, values, token) async => action == 'refresh'
          ? _response(now, refresh: 'reconnected-session')
          : {'bookings': []};
      await restarted.invokeFunction(
        'client-bookings',
        'list',
        {},
        ownerId: owner.id,
      );
      expect(api.requests.map((request) => request.action), [
        'refresh',
        'list',
      ]);
      expect(restarted.isOffline, isFalse);
      expect(tokens.token, contains('reconnected-session'));
    },
  );

  test(
    'reconnection validates an unexpired cached session before cloud access',
    () async {
      final owner = await auth.login(
        'owner@example.com',
        _password,
        rememberMe: true,
      );
      var online = false;
      final restarted = repository(isOnline: () => online);
      await restarted.restoreSession();
      online = true;
      api.requests.clear();
      api.handler = (action, values, token) async =>
          action == 'account' ? {'user': _user()} : {'bookings': []};
      await restarted.invokeFunction(
        'client-bookings',
        'list',
        {},
        ownerId: owner.id,
      );
      expect(api.requests.map((request) => request.action), [
        'account',
        'list',
      ]);
      expect(restarted.isOffline, isFalse);
    },
  );

  test(
    'background revalidation reports availability and preserves deadline',
    () async {
      final owner = await auth.login(
        'owner@example.com',
        _password,
        rememberMe: true,
      );
      var online = false;
      final restarted = repository(isOnline: () => online);
      await restarted.restoreSession();
      final stored = jsonDecode(tokens.token!) as Map<String, dynamic>;
      online = true;
      now = now.add(const Duration(hours: 2));
      api.handler = (action, values, token) async =>
          _response(now, refresh: 'back-online');
      final changed = expectLater(restarted.onAvailabilityChanged, emits(null));
      await restarted.revalidateSession();
      await changed;
      expect(restarted.currentUser?.id, owner.id);
      expect(restarted.isOffline, isFalse);
      expect(
        (jsonDecode(tokens.token!) as Map)['remember_until'],
        stored['remember_until'],
      );
    },
  );

  test(
    'revocation on reconnect closes offline identity before cloud mutation',
    () async {
      final owner = await auth.login(
        'owner@example.com',
        _password,
        rememberMe: true,
      );
      var online = false;
      final restarted = repository(isOnline: () => online);
      await restarted.restoreSession();
      online = true;
      api.requests.clear();
      api.handler = (action, values, token) async =>
          throw const SupabaseAccountApiException(
            'Session ended.',
            code: 'invalid_session',
            status: 401,
          );
      final ended = expectLater(restarted.onSessionInvalidated, emits(null));
      await expectLater(
        restarted.invokeFunction(
          'client-bookings',
          'submit',
          {},
          ownerId: owner.id,
        ),
        throwsA(isA<SupabaseAccountApiException>()),
      );
      await ended;
      expect(api.requests.single.action, 'account');
      expect(restarted.currentUser, isNull);
      expect(tokens.token, isNull);
    },
  );

  test('invalid refresh response does not activate offline fallback', () async {
    await auth.login('owner@example.com', _password, rememberMe: true);
    api.handler = (action, values, token) async => {
      'session': {'access_token': 'incomplete'},
    };
    final restarted = repository();
    await expectLater(
      restarted.restoreSession(),
      throwsA(isA<AuthException>()),
    );
    expect(restarted.currentUser, isNull);
    expect(restarted.isOffline, isFalse);
  });

  test(
    'failed revalidation cannot be bypassed by a second cloud request',
    () async {
      final owner = await auth.login(
        'owner@example.com',
        _password,
        rememberMe: true,
      );
      var online = false;
      final restarted = repository(isOnline: () => online);
      await restarted.restoreSession();
      online = true;
      api.requests.clear();
      api.handler = (action, values, token) async => {
        'user': 'invalid response',
      };
      for (var attempt = 0; attempt < 2; attempt++) {
        await expectLater(
          restarted.invokeFunction(
            'client-bookings',
            'submit',
            {},
            ownerId: owner.id,
          ),
          throwsA(isA<AuthException>()),
        );
      }
      expect(api.requests.map((request) => request.action), [
        'account',
        'account',
      ]);
      expect(restarted.currentUser?.id, owner.id);
    },
  );

  test('application rejection reports service recovery without bypassing revalidation', () async {
    final owner = await auth.login(
      'owner@example.com',
      _password,
      rememberMe: true,
    );
    var online = false;
    final restarted = repository(isOnline: () => online);
    await restarted.restoreSession();
    online = true;
    api.requests.clear();
    api.handler = (action, values, token) async =>
        throw const SupabaseAccountApiException(
          'Account service configuration error.',
          code: 'account_setup_required',
          status: 400,
        );
    for (var attempt = 0; attempt < 2; attempt++) {
      await expectLater(
        restarted.invokeFunction(
          'client-bookings',
          'submit',
          {},
          ownerId: owner.id,
        ),
        throwsA(isA<SupabaseAccountApiException>()),
      );
      expect(restarted.isOffline, isFalse);
    }
    expect(api.requests.map((request) => request.action), [
      'account',
      'account',
    ]);
    expect(restarted.currentUser?.id, owner.id);
  });

  test(
    'refresh cannot switch the owner to a different remote identity',
    () async {
      await auth.login('owner@example.com', _password, rememberMe: true);
      api.handler = (action, values, token) async =>
          _response(now, subject: _otherSubject);
      final restarted = repository();
      await expectLater(
        restarted.restoreSession(),
        throwsA(isA<AuthException>()),
      );
      expect(restarted.currentUser, isNull);
      expect(tokens.token, isNull);
      expect(await cache.find(_issuer, _otherSubject), isNull);
    },
  );

  test(
    'profile email changes retain UUID owner and require no password',
    () async {
      final account = await auth.login(
        'owner@example.com',
        _password,
        rememberMe: true,
      );
      api.handler = (action, values, token) async {
        expect(action, 'update_profile');
        expect(token, 'access-one');
        expect(values.keys, unorderedEquals(['name', 'email']));
        return {'user': _user(email: 'new@example.com', name: 'New Owner')};
      };
      final changed = await auth.updateProfile(
        name: 'New Owner',
        email: 'new@example.com',
      );
      expect(changed.id, account.id);
      expect(auth.currentUser?.email, 'new@example.com');
      expect((await cache.find(_issuer, _subject))?.id, account.id);
      expect(tokens.token, contains('new@example.com'));
    },
  );

  test('failed deletion preserves identity and records; success cascades only its owner', () async {
    final account = await auth.login(
      'owner@example.com',
      _password,
      rememberMe: true,
    );
    final other = await cache.save(
      issuer: _issuer,
      subject: _otherSubject,
      name: 'Other Owner',
      email: 'other@example.com',
    );
    final store = SqliteRecordStore(database);
    await store.put(account.id, 'vehicle', 'same-id', {'model': 'Mine'});
    await store.put(other.id, 'vehicle', 'same-id', {'model': 'Theirs'});
    api.handler = (action, values, token) async =>
        throw const SupabaseAccountApiException(
          'Incorrect password.',
          code: 'current_password_invalid',
          status: 400,
        );
    await expectLater(
      auth.deleteAccount('Wrong!123'),
      throwsA(isA<AuthException>()),
    );
    expect(auth.currentUser?.id, account.id);
    expect(await store.list(account.id, 'vehicle'), hasLength(1));
    expect(tokens.token, isNotNull);
    api.handler = (action, values, token) async {
      expect(action, 'delete_account');
      expect(token, 'access-one');
      expect(values, {'password': _password});
      return {'ok': true};
    };
    await auth.deleteAccount(_password);
    expect(auth.currentUser, isNull);
    expect(tokens.token, isNull);
    expect(await store.list(account.id, 'vehicle'), isEmpty);
    expect(await cache.find(_issuer, _subject), isNull);
    expect((await store.list(other.id, 'vehicle')).single['model'], 'Theirs');
  });

  test('expired authenticated session emits one lifecycle event', () async {
    await auth.login('owner@example.com', _password, rememberMe: true);
    final ended = expectLater(auth.onSessionInvalidated, emits(null));
    api.handler = (action, values, token) async =>
        throw const SupabaseAccountApiException(
          'Session ended.',
          code: 'invalid_session',
          status: 401,
        );
    await expectLater(
      auth.updateProfile(name: 'Owner Name', email: 'owner@example.com'),
      throwsA(isA<AuthException>()),
    );
    await ended;
    expect(auth.currentUser, isNull);
    expect(tokens.token, isNull);
  });

  test(
    'password change rotates session; recovery never signs the app in',
    () async {
      final account = await auth.login(
        'owner@example.com',
        _password,
        rememberMe: true,
      );
      api.handler = (action, values, token) async {
        if (action == 'change_password') {
          expect(values['current_password'], _password);
          expect(values['new_password'], 'Changed!2026');
          return _response(now, refresh: 'new-password-session');
        }
        return {'ok': true};
      };
      await auth.changePassword(_password, 'Changed!2026');
      expect(auth.currentUser?.id, account.id);
      expect(tokens.token, contains('new-password-session'));
      await auth.logout();
      await auth.requestPasswordRecovery('owner@example.com');
      await auth.resetPasswordWithCode(
        email: 'owner@example.com',
        token: '123456',
        newPassword: 'Recovered!2026',
      );
      expect(auth.currentUser, isNull);
      expect(tokens.token, isNull);
      expect(api.requests.last.action, 'reset_password');
    },
  );

  test('offline logout still erases device credentials', () async {
    await auth.login('owner@example.com', _password, rememberMe: true);
    api.handler = (action, values, token) async =>
        throw const AuthException('Offline');
    await auth.logout();
    expect(auth.currentUser, isNull);
    expect(tokens.token, isNull);
  });

  test(
    'corrupt or wrong-project secure storage never opens an owner',
    () async {
      tokens.token = '{invalid';
      expect(await auth.restoreSession(), isNull);
      tokens.token = jsonEncode({
        'issuer': 'https://other.supabase.co',
        'remember_until': now.add(const Duration(days: 1)).toIso8601String(),
        ..._response(now),
      });
      expect(await auth.restoreSession(), isNull);
      expect(api.requests, isEmpty);
    },
  );

  test('server-only keys and insecure URLs are rejected before networking', () {
    for (final key in ['sb_secret_test-server-key', 'not-a-key']) {
      expect(
        () => SupabaseAccountConfig(url: _issuer, publishableKey: key),
        throwsA(isA<AuthException>()),
      );
    }
    final serviceJwt =
        'header.${base64Url.encode(utf8.encode('{"role":"service_role"}'))}.signature';
    expect(
      () => SupabaseAccountConfig(url: _issuer, publishableKey: serviceJwt),
      throwsA(isA<AuthException>()),
    );
    expect(
      () => SupabaseAccountConfig(
        url: 'http://project.supabase.co',
        publishableKey: 'sb_publishable_test_client_key',
      ),
      throwsA(isA<AuthException>()),
    );
  });

  test('HTTP sends only public key and caller token, redacts unexpected response text', () async {
    const upstreamSecret = 'unexpected-private-upstream-text';
    final config = SupabaseAccountConfig(
      url: _issuer,
      publishableKey: 'sb_publishable_test_client_key',
    );
    final gateway = HttpSupabaseAccountApi(
      config,
      client: MockClient((request) async {
        expect(request.url.toString(), '$_issuer/functions/v1/client-account');
        expect(request.headers['apikey'], config.publishableKey);
        expect(request.headers['Authorization'], 'Bearer caller-access');
        expect(request.followRedirects, isFalse);
        expect(jsonDecode(request.body)['action'], 'account');
        return http.Response(
          jsonEncode({
            'error': {'code': 'unexpected_code', 'message': upstreamSecret},
          }),
          500,
        );
      }),
    );
    addTearDown(gateway.close);
    await expectLater(
      gateway.call('account', {}, accessToken: 'caller-access'),
      throwsA(
        isA<AuthException>().having(
          (error) => error.message,
          'safe message',
          isNot(contains(upstreamSecret)),
        ),
      ),
    );
  });
}
