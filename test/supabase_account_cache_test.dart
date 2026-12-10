import 'dart:io';

import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/core/storage/record_store.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/auth/supabase_account_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  const issuer = 'https://project-a.supabase.co/auth/v1';
  const otherIssuer = 'https://project-b.supabase.co/auth/v1';
  const subject = 'a50c7f96-8db8-44c3-81eb-5d2130e254cb';
  const otherSubject = '8c5ae88b-6f77-4857-8810-d610c203f3ee';
  late LocalDatabase database;
  late SupabaseAccountCache cache;
  late SqliteRecordStore records;

  setUp(() {
    database = LocalDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    cache = SupabaseAccountCache(database);
    records = SqliteRecordStore(database);
  });
  tearDown(() => database.close());

  Future<int> addLegacyOwner(String email) async {
    final db = await database.database;
    return db.insert('users', {
      'name': 'Legacy owner',
      'email': email,
      'password_hash': 'existing-local-password-hash',
      'password_salt': 'existing-local-password-salt',
      'password_iterations': 210000,
      'failed_attempts': 2,
      'created_at': 1234,
    });
  }

  Future<Account> save({
    String project = issuer,
    String userId = subject,
    String name = 'Remote owner',
    String email = 'owner@example.com',
  }) => cache.save(issuer: project, subject: userId, name: name, email: email);

  test('matching email never claims legacy ownership', () async {
    final legacyId = await addLegacyOwner('owner@example.com');
    final db = await database.database;
    final originalLegacy = (await db.query(
      'users',
      where: 'id != ?',
      whereArgs: [LocalDatabase.guestOwnerId],
    )).single;
    await records.put(legacyId, 'vehicle', 'car', {'model': 'Legacy car'});

    final remote = await save();

    expect(remote.id, isNot(legacyId));
    expect(remote.email, 'owner@example.com');
    expect(await records.list(remote.id, 'vehicle'), isEmpty);
    expect(
      (await records.list(legacyId, 'vehicle')).single['model'],
      'Legacy car',
    );
    expect(
      (await db.query('users', where: 'id = ?', whereArgs: [legacyId])).single,
      originalLegacy,
    );
    final remoteRow = (await db.query(
      'users',
      where: 'id = ?',
      whereArgs: [remote.id],
    )).single;
    expect(AuthValidation.email(remoteRow['email'] as String), isNotNull);
    expect(remoteRow['email'], isNot(remote.email));
    expect(remoteRow['password_hash'], isNot(originalLegacy['password_hash']));
    expect((await cache.find(issuer, subject))?.id, remote.id);
  });

  test('identity survives profile changes and cache reconstruction', () async {
    final original = await save();
    await records.put(original.id, 'vehicle', 'car', {'model': 'Remote car'});
    final db = await database.database;
    final internalEmail = (await db.query(
      'users',
      where: 'id = ?',
      whereArgs: [original.id],
    )).single['email'];
    await addLegacyOwner('changed@example.com');

    final updated = await save(
      name: 'Updated owner',
      email: 'changed@example.com',
    );
    final reloaded = await SupabaseAccountCache(database).find(issuer, subject);

    expect(updated.id, original.id);
    expect(reloaded?.id, original.id);
    expect(reloaded?.name, 'Updated owner');
    expect(reloaded?.email, 'changed@example.com');
    expect(
      (await records.list(updated.id, 'vehicle')).single['model'],
      'Remote car',
    );
    final updatedRow = (await db.query(
      'users',
      where: 'id = ?',
      whereArgs: [updated.id],
    )).single;
    expect(updatedRow['email'], internalEmail);
    expect(await db.query('remote_identities'), hasLength(1));
  });

  test('issuer and subject both scope remote account ownership', () async {
    final first = await save();
    final sameSubjectOtherProject = await save(project: otherIssuer);
    final sameEmailOtherSubject = await save(userId: otherSubject);

    expect({
      first.id,
      sameSubjectOtherProject.id,
      sameEmailOtherSubject.id,
    }, hasLength(3));
    await records.put(first.id, 'vehicle', 'same-id', {'model': 'First'});
    await records.put(sameSubjectOtherProject.id, 'vehicle', 'same-id', {
      'model': 'Second',
    });
    expect((await records.list(first.id, 'vehicle')).single['model'], 'First');
    final projectVehicles = await records.list(
      sameSubjectOtherProject.id,
      'vehicle',
    );
    expect(projectVehicles.single['model'], 'Second');
    expect(await cache.find(otherIssuer, otherSubject), isNull);
  });

  test('concurrent saves allocate one owner for a remote identity', () async {
    final accounts = await Future.wait([
      save(),
      SupabaseAccountCache(database).save(
        issuer: issuer,
        subject: subject,
        name: 'Same identity',
        email: 'owner@example.com',
      ),
    ]);

    expect(accounts.map((account) => account.id).toSet(), hasLength(1));
    final db = await database.database;
    expect(
      await db.query(
        'users',
        where: 'id != ?',
        whereArgs: [LocalDatabase.guestOwnerId],
      ),
      hasLength(1),
    );
    expect(await db.query('remote_identities'), hasLength(1));
  });

  test('deletion cascades only its owner and is safe to repeat', () async {
    final legacyId = await addLegacyOwner('owner@example.com');
    final first = await save();
    final second = await save(userId: otherSubject);
    final otherProject = await save(project: otherIssuer);
    final db = await database.database;
    for (final ownerId in [legacyId, first.id, second.id, otherProject.id]) {
      await records.put(ownerId, 'vehicle', 'same-car', {
        'model': 'Car $ownerId',
      });
      await records.put(ownerId, 'booking', 'booking', {
        'status': 'draft',
      }, vehicleId: 'same-car');
      await db.insert('sessions', {
        'token_hash': 'session-$ownerId',
        'owner_id': ownerId,
        'created_at': 0,
        'expires_at': 9999999999999,
      });
    }

    await cache.delete(issuer, subject);
    await cache.delete(issuer, subject);

    expect(await cache.find(issuer, subject), isNull);
    expect(await records.list(first.id, 'vehicle'), isEmpty);
    expect(await records.list(first.id, 'booking'), isEmpty);
    expect(
      await db.query('users', where: 'id = ?', whereArgs: [first.id]),
      isEmpty,
    );
    expect(
      await db.query('sessions', where: 'owner_id = ?', whereArgs: [first.id]),
      isEmpty,
    );
    for (final ownerId in [legacyId, second.id, otherProject.id]) {
      expect(
        (await records.list(ownerId, 'vehicle')).single['model'],
        'Car $ownerId',
      );
      expect(await records.list(ownerId, 'booking'), hasLength(1));
      expect(
        await db.query('sessions', where: 'owner_id = ?', whereArgs: [ownerId]),
        hasLength(1),
      );
    }
    expect((await cache.find(issuer, otherSubject))?.id, second.id);
    expect((await cache.find(otherIssuer, subject))?.id, otherProject.id);
    expect(await db.query('remote_identities'), hasLength(2));
  });

  test('an unknown identity cannot delete another owner', () async {
    final first = await save();
    await records.put(first.id, 'vehicle', 'car', {'model': 'Retained car'});

    await cache.delete(otherIssuer, subject);
    await cache.delete(issuer, otherSubject);

    expect((await cache.find(issuer, subject))?.id, first.id);
    expect(
      (await records.list(first.id, 'vehicle')).single['model'],
      'Retained car',
    );
  });

  test('empty required values cannot allocate an owner', () async {
    for (final field in ['issuer', 'subject', 'name', 'email']) {
      final values = {
        'issuer': issuer,
        'subject': subject,
        'name': 'Owner',
        'email': 'owner@example.com',
      };
      values[field] = ' \t ';
      await expectLater(
        cache.save(
          issuer: values['issuer']!,
          subject: values['subject']!,
          name: values['name']!,
          email: values['email']!,
        ),
        throwsArgumentError,
      );
    }
    await expectLater(cache.find(' ', subject), throwsArgumentError);
    await expectLater(cache.find(issuer, ''), throwsArgumentError);
    await expectLater(cache.delete('', subject), throwsArgumentError);
    await expectLater(cache.delete(issuer, ' '), throwsArgumentError);
    expect(
      await (await database.database).query(
        'users',
        where: 'id != ?',
        whereArgs: [LocalDatabase.guestOwnerId],
      ),
      isEmpty,
    );
  });

  test('v2 upgrade preserves legacy accounts and records', () async {
    final directory = await Directory.systemTemp.createTemp(
      'carcare-cache-migration-',
    );
    final path = p.join(directory.path, 'v2.db');
    final old = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 2,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, version) async {
          await db.execute('''CREATE TABLE users (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL, email TEXT NOT NULL UNIQUE COLLATE NOCASE,
            password_hash TEXT NOT NULL, password_salt TEXT NOT NULL,
            password_iterations INTEGER NOT NULL,
            failed_attempts INTEGER NOT NULL DEFAULT 0, lockout_until INTEGER,
            created_at INTEGER NOT NULL
          )''');
          await db.execute('''CREATE TABLE sessions (
            token_hash TEXT PRIMARY KEY,
            owner_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            expires_at INTEGER NOT NULL, created_at INTEGER NOT NULL
          )''');
          await db.execute('''CREATE TABLE records (
            owner_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            kind TEXT NOT NULL, id TEXT NOT NULL, vehicle_id TEXT,
            data TEXT NOT NULL, updated_at INTEGER NOT NULL,
            PRIMARY KEY (owner_id, kind, id)
          )''');
          await db.execute(
            'CREATE INDEX records_vehicle ON '
            'records(owner_id, vehicle_id, kind)',
          );
          await db.execute(
            'CREATE INDEX sessions_expiry ON sessions(expires_at)',
          );
          await db.execute('CREATE INDEX sessions_owner ON sessions(owner_id)');
        },
      ),
    );
    for (var ownerId = 1; ownerId <= 2; ownerId++) {
      await old.insert('users', {
        'id': ownerId,
        'name': 'Legacy $ownerId',
        'email': 'legacy-$ownerId@example.com',
        'password_hash': 'hash-$ownerId',
        'password_salt': 'salt-$ownerId',
        'password_iterations': 210000,
        'failed_attempts': ownerId,
        'lockout_until': 1111 + ownerId,
        'created_at': 1000 + ownerId,
      });
      await old.insert('sessions', {
        'token_hash': 'token-$ownerId',
        'owner_id': ownerId,
        'created_at': 2000,
        'expires_at': 3000,
      });
      await old.insert('records', {
        'owner_id': ownerId,
        'kind': 'vehicle',
        'id': 'same-car',
        'vehicle_id': 'same-car',
        'data': '{"model":"Legacy $ownerId"}',
        'updated_at': 4000,
      });
    }
    final originalUsers = await old.query('users', orderBy: 'id');
    final originalRecords = await old.query('records', orderBy: 'owner_id');
    final originalSessions = await old.query('sessions', orderBy: 'owner_id');
    await old.close();

    final upgraded = LocalDatabase(factory: databaseFactoryFfi, path: path);
    try {
      final db = await upgraded.database;
      expect(await db.getVersion(), LocalDatabase.schemaVersion);
      expect(
        await db.query(
          'users',
          where: 'id != ?',
          whereArgs: [LocalDatabase.guestOwnerId],
          orderBy: 'id',
        ),
        originalUsers,
      );
      expect(await db.query('records', orderBy: 'owner_id'), originalRecords);
      expect(await db.query('sessions', orderBy: 'owner_id'), originalSessions);
      expect(await db.query('remote_identities'), isEmpty);

      final remote = await SupabaseAccountCache(upgraded).save(
        issuer: issuer,
        subject: subject,
        name: 'Remote owner',
        email: 'legacy-1@example.com',
      );
      expect(remote.id, greaterThan(2));
      expect(await db.query('records', orderBy: 'owner_id'), originalRecords);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    } finally {
      await upgraded.close();
      await databaseFactoryFfi.deleteDatabase(path);
      await directory.delete();
    }
  });
}
