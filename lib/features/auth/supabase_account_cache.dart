import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../core/storage/local_database.dart';
import 'auth_repository.dart';

/// Maps a verified remote identity to an isolated local record owner.
///
/// The issuer identifies the Supabase project. Email is display data, never an
/// identity or a reason to claim an existing local account's records.
class SupabaseAccountCache {
  SupabaseAccountCache(this.database);

  final LocalDatabase database;

  Future<Account> save({
    required String issuer,
    required String subject,
    required String name,
    required String email,
    String? phone,
    int status = 1,
  }) async {
    final identityIssuer = _required(issuer, 'issuer');
    final identitySubject = _required(subject, 'subject');
    final displayName = _required(name, 'name');
    final actualEmail = _required(email, 'email');
    final db = await database.database;
    return db.transaction((txn) async {
      final existing = await _find(txn, identityIssuer, identitySubject);
      if (existing != null) {
        await txn.update(
          'users',
          {'name': displayName},
          where: 'id = ?',
          whereArgs: [existing.id],
        );
        await txn.update(
          'remote_identities',
          {'actual_email': actualEmail, 'phone': phone, 'status': status},
          where: 'issuer = ? AND subject = ?',
          whereArgs: [identityIssuer, identitySubject],
        );
        return Account(
          id: existing.id,
          name: displayName,
          email: actualEmail,
          phone: phone,
          status: status,
        );
      }

      // The legacy users table supplies integer foreign-key owners. Its email
      // and credential columns remain for existing local accounts. Remote
      // owners use a collision-free internal identifier that email validation
      // rejects, and an inert hash that no derived password can match.
      // Lowercase hex also remains injective under users.email's NOCASE index.
      final identity = utf8
          .encode(jsonEncode([identityIssuer, identitySubject]))
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
      final ownerId = await txn.insert('users', {
        'name': displayName,
        'email': 'supabase:$identity',
        'password_hash': '!remote-authentication-only!',
        'password_salt': '',
        'password_iterations': 1,
        'created_at': DateTime.now().toUtc().millisecondsSinceEpoch,
      });
      await txn.insert('remote_identities', {
        'issuer': identityIssuer,
        'subject': identitySubject,
        'owner_id': ownerId,
        'actual_email': actualEmail,
        'phone': phone,
        'status': status,
      });
      return Account(
        id: ownerId,
        name: displayName,
        email: actualEmail,
        phone: phone,
        status: status,
      );
    });
  }

  Future<Account?> find(String issuer, String subject) async {
    final identityIssuer = _required(issuer, 'issuer');
    final identitySubject = _required(subject, 'subject');
    return _find(await database.database, identityIssuer, identitySubject);
  }

  Future<void> delete(String issuer, String subject) async {
    final identityIssuer = _required(issuer, 'issuer');
    final identitySubject = _required(subject, 'subject');
    final db = await database.database;
    await db.transaction((txn) async {
      final account = await _find(txn, identityIssuer, identitySubject);
      if (account == null) return;
      // Foreign keys remove only this mapped owner's records and sessions, as
      // well as the mapping itself. Unrelated local/remote owners are retained.
      await txn.delete('users', where: 'id = ?', whereArgs: [account.id]);
    });
  }

  static Future<Account?> _find(
    DatabaseExecutor db,
    String issuer,
    String subject,
  ) async {
    final rows = await db.rawQuery(
      '''SELECT users.id, users.name, remote_identities.actual_email AS email,
      remote_identities.phone, remote_identities.status
      FROM remote_identities
      INNER JOIN users ON users.id = remote_identities.owner_id
      WHERE remote_identities.issuer = ? AND remote_identities.subject = ?
      LIMIT 1''',
      [issuer, subject],
    );
    return rows.isEmpty ? null : Account.fromMap(rows.single);
  }

  static String _required(String value, String field) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) throw ArgumentError('$field must not be empty.');
    return trimmed;
  }
}
