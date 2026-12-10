import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/core/storage/record_store.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  const password = 'Carcare!2026';
  late LocalDatabase database;
  late MemorySessionTokenStore tokens;
  late LocalAuthRepository auth;
  late DateTime now;

  setUp(() {
    now = DateTime.utc(2026, 10, 29, 9);
    database = LocalDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    tokens = MemorySessionTokenStore();
    auth = LocalAuthRepository(database, tokenStore: tokens, clock: () => now);
  });
  tearDown(() => database.close());

  Future<Account> register({
    String email = 'owner@example.com',
    String name = 'Vehicle Owner',
  }) => auth.register(name: name, email: email, password: password);

  test('validates names, email and strong passwords', () async {
    expect(AuthValidation.name(' '), isNotNull);
    expect(AuthValidation.email('not-an-address'), isNotNull);
    expect(AuthValidation.password('Password1'), isNotNull);
    expect(AuthValidation.password('PASSWORD1!'), isNotNull);
    expect(AuthValidation.password('password1!'), isNotNull);
    expect(AuthValidation.password('Password!'), isNotNull);
    expect(AuthValidation.password(password), isNull);
    await expectLater(
      auth.register(name: 'A', email: 'bad', password: 'x'),
      throwsA(isA<AuthException>()),
    );
  });

  test(
    'registers normalized accounts with unique salts and no plaintext password',
    () async {
      final first = await register(email: ' Owner@Example.COM ');
      final second = await register(email: 'second@example.com');
      expect(first.email, 'owner@example.com');
      expect(
        auth.currentUser,
        isNull,
        reason: 'Registration is not email verification or login.',
      );
      final db = await database.database;
      final users = await db.query(
        'users',
        where: 'id != ?',
        whereArgs: [LocalDatabase.guestOwnerId],
        orderBy: 'id',
      );
      expect(users.first['password_hash'], isNot(password));
      expect(users.first['password_hash'], isNot(users.last['password_hash']));
      expect(users.first['password_salt'], isNot(users.last['password_salt']));
      expect(users.first['password_iterations'], greaterThanOrEqualTo(210000));
      expect(second.id, isNot(first.id));
      await expectLater(
        register(email: 'OWNER@example.com'),
        throwsA(isA<AuthException>()),
      );
      final loggedIn = await auth.login(
        'OWNER@EXAMPLE.COM',
        password,
        rememberMe: false,
      );
      expect(loggedIn.id, first.id);
      await auth.logout();
      expect(auth.currentUser, isNull);
    },
  );

  test('three failed attempts persist a 15-minute lockout across repository restart', () async {
    await register();
    for (var index = 0; index < 3; index++) {
      await expectLater(
        auth.login('owner@example.com', 'Wrong!2026', rememberMe: false),
        throwsA(isA<AuthException>()),
      );
    }
    auth = LocalAuthRepository(database, tokenStore: tokens, clock: () => now);
    await expectLater(
      auth.login('owner@example.com', password, rememberMe: false),
      throwsA(
        isA<AuthException>().having(
          (error) => error.lockedUntil,
          'deadline',
          now.add(const Duration(minutes: 15)),
        ),
      ),
    );
    now = now.add(const Duration(minutes: 14));
    await expectLater(
      auth.login('owner@example.com', password, rememberMe: false),
      throwsA(isA<AuthException>()),
    );
    now = now.add(const Duration(minutes: 1));
    expect(
      (await auth.login(
        'owner@example.com',
        password,
        rememberMe: false,
      )).email,
      'owner@example.com',
    );
    final row = (await (await database.database).query(
      'users',
      where: 'id != ?',
      whereArgs: [LocalDatabase.guestOwnerId],
    )).single;
    expect(row['failed_attempts'], 0);
    expect(row['lockout_until'], isNull);
  });

  test(
    'Remember Me restores an opaque hashed session and expires after 30 days',
    () async {
      final account = await register();
      await auth.login(account.email, password, rememberMe: true);
      final token = tokens.token;
      expect(token, isNotNull);
      final session = (await (await database.database).query('sessions'))
          .single;
      expect(session['token_hash'], isNot(token));
      final restarted = LocalAuthRepository(
        database,
        tokenStore: tokens,
        clock: () => now,
      );
      expect((await restarted.restoreSession())?.id, account.id);
      now = now.add(const Duration(days: 30, seconds: 1));
      expect(await restarted.restoreSession(), isNull);
      expect(tokens.token, isNull);
      expect(await (await database.database).query('sessions'), isEmpty);
    },
  );

  test(
    'without Remember Me a new process cannot restore the session',
    () async {
      final account = await register();
      await auth.login(account.email, password, rememberMe: false);
      expect(auth.currentUser?.id, account.id);
      expect(tokens.token, isNull);
      final restarted = LocalAuthRepository(
        database,
        tokenStore: tokens,
        clock: () => now,
      );
      expect(await restarted.restoreSession(), isNull);
    },
  );

  test('password changes use the signed-in account, rotate sessions and reject old password', () async {
    final account = await register();
    await auth.login(account.email, password, rememberMe: true);
    final oldToken = tokens.token!;
    await expectLater(
      auth.changePassword(password),
      throwsA(isA<AuthException>()),
    );
    await auth.changePassword('Changed!2026');
    expect(tokens.token, isNot(oldToken));
    expect(auth.currentUser?.id, account.id);
    final oldTokens = MemorySessionTokenStore()..token = oldToken;
    final otherProcess = LocalAuthRepository(
      database,
      tokenStore: oldTokens,
      clock: () => now,
    );
    expect(await otherProcess.restoreSession(), isNull);
    await auth.logout();
    await expectLater(
      auth.login(account.email, password, rememberMe: false),
      throwsA(isA<AuthException>()),
    );
    expect(
      (await auth.login(account.email, 'Changed!2026', rememberMe: false)).id,
      account.id,
    );
  });

  test('profile updates enforce uniqueness and deletion cascades only the account data', () async {
    final account = await register();
    final other = await register(email: 'other@example.com');
    await auth.login(account.email, password, rememberMe: true);
    await expectLater(
      auth.updateProfile(name: 'New Name', email: other.email),
      throwsA(isA<AuthException>()),
    );
    final updated = await auth.updateProfile(
      name: 'New Name',
      email: 'new@example.com',
    );
    expect(updated.id, account.id);
    expect(updated.name, 'New Name');
    expect(auth.currentUser?.email, 'new@example.com');
    final records = SqliteRecordStore(database);
    await records.put(account.id, 'vehicle', 'same-id', {'model': 'My car'});
    await records.put(account.id, 'booking', 'booking-1', {
      'status': 'draft',
    }, vehicleId: 'same-id');
    await records.put(other.id, 'vehicle', 'same-id', {'model': 'Other car'});
    expect(
      (await records.list(account.id, 'vehicle')).single['model'],
      'My car',
    );
    expect(
      (await records.list(other.id, 'vehicle')).single['model'],
      'Other car',
    );
    await auth.deleteAccount();
    expect(auth.currentUser, isNull);
    expect(tokens.token, isNull);
    expect(await records.list(account.id, 'vehicle'), isEmpty);
    expect(await records.list(account.id, 'booking'), isEmpty);
    expect(
      (await records.list(other.id, 'vehicle')).single['model'],
      'Other car',
    );
    final db = await database.database;
    expect(
      await db.query(
        'sessions',
        where: 'owner_id = ?',
        whereArgs: [account.id],
      ),
      isEmpty,
    );
    expect(
      (await db.query(
        'users',
        where: 'id != ?',
        whereArgs: [LocalDatabase.guestOwnerId],
      )).single['id'],
      other.id,
    );
  });

  test('vehicle removal deletes owned linked data without touching another account', () async {
    final account = await register();
    final other = await register(email: 'other@example.com');
    final records = SqliteRecordStore(database);
    await records.put(account.id, 'vehicle', 'car-1', {'make': 'Proton'});
    await records.put(account.id, 'telemetry', 'scan-1', {
      'rpm': 900,
    }, vehicleId: 'car-1');
    await records.put(account.id, 'telemetry', 'scan-2', {
      'rpm': 800,
    }, vehicleId: 'car-2');
    await records.put(other.id, 'telemetry', 'scan-1', {
      'rpm': 700,
    }, vehicleId: 'car-1');
    await records.removeVehicle(account.id, 'car-1');
    expect(await records.list(account.id, 'vehicle'), isEmpty);
    expect((await records.list(account.id, 'telemetry')).single['rpm'], 800);
    expect((await records.list(other.id, 'telemetry')).single['rpm'], 700);
    expect(
      await (await database.database).getVersion(),
      LocalDatabase.schemaVersion,
    );
  });
}
