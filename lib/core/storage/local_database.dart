import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Single local database, with an injectable factory/path for SQLite tests.
class LocalDatabase {
  LocalDatabase({
    DatabaseFactory? factory,
    this.path,
    this.singleInstance = true,
  }) : _factory = factory ?? databaseFactory;
  static const schemaVersion = 5;
  // Reserved device workspace; never an authenticated or cloud identity.
  static const guestOwnerId = 0;
  final DatabaseFactory _factory;
  final bool singleInstance;
  final String? path;
  Future<Database>? _opening;
  Future<Database> get database => _opening ??= _open();

  Future<Database> _open() async {
    final dbPath =
        path ?? p.join(await _factory.getDatabasesPath(), 'carcare.db');
    return _factory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        singleInstance: singleInstance,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: (db, version) => _migrate(db, 0, version),
        onUpgrade: _migrate,
      ),
    );
  }

  static Future<void> _migrate(Database db, int from, int to) async {
    // Existing local owners and their records remain separate from cloud users.
    if (from < 1 && to >= 1) {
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
    }
    if (from < 2 && to >= 2) {
      await db.execute(
        'CREATE INDEX records_vehicle ON records(owner_id, vehicle_id, kind)',
      );
      await db.execute('CREATE INDEX sessions_expiry ON sessions(expires_at)');
      await db.execute('CREATE INDEX sessions_owner ON sessions(owner_id)');
    }
    if (from < 3 && to >= 3) {
      await db.execute('''CREATE TABLE remote_identities (
        issuer TEXT NOT NULL, subject TEXT NOT NULL,
        owner_id INTEGER NOT NULL UNIQUE
          REFERENCES users(id) ON DELETE CASCADE,
        actual_email TEXT NOT NULL,
        PRIMARY KEY (issuer, subject)
      )''');
    }
    if (from < 4 && to >= 4) {
      await db.execute('ALTER TABLE remote_identities ADD COLUMN phone TEXT');
      await db.execute(
        'ALTER TABLE remote_identities ADD COLUMN status INTEGER NOT NULL DEFAULT 1',
      );
    }
    if (from < 5 && to >= 5) {
      await db.insert('users', {
        'id': guestOwnerId,
        'name': 'Guest',
        // Not a valid login email; this row only satisfies local foreign keys.
        'email': '__device_guest__',
        'password_hash': '',
        'password_salt': '',
        'password_iterations': 0,
        'created_at': DateTime.now().toUtc().millisecondsSinceEpoch,
      });
    }
  }

  Future<void> close() async {
    final opening = _opening;
    _opening = null;
    if (opening != null) await (await opening).close();
  }
}
