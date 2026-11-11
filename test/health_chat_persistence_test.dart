import 'dart:io';

import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/core/storage/record_store.dart';
import 'package:carcare_mobileapp/features/health/chat_repository.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(sqfliteFfiInit);
  test('real SQLite restart, account/vehicle isolation, delete, clear and vehicle cascade', () async {
    final directory = await Directory.systemTemp.createTemp(
      'carcare-chat-test-',
    );
    final path = '${directory.path}/chat.db';
    var database = LocalDatabase(factory: databaseFactoryFfi, path: path);
    addTearDown(() async {
      await database.close();
      await directory.delete(recursive: true);
    });
    final db = await database.database;
    for (final owner in [1, 2]) {
      await db.insert('users', {
        'id': owner,
        'name': 'Owner $owner',
        'email': 'owner$owner@example.com',
        'password_hash': 'unused',
        'password_salt': 'unused',
        'password_iterations': 1,
        'created_at': 0,
      });
    }
    var store = SqliteRecordStore(database);
    var vehicles = LocalVehicleRepository(store);
    for (final (owner, id) in [(1, 'one'), (1, 'two'), (2, 'one')]) {
      await vehicles.save(
        owner,
        Vehicle(
          id: id,
          ownerId: owner,
          plate: 'ABC$id',
          make: 'Proton',
          model: 'Saga',
          year: 2020,
          mileage: 100,
        ),
      );
    }
    var chats = HealthChatRepository(store, vehicles);
    final first = await chats.append(1, 'one', 'user', 'Explain RPM');
    await chats.append(1, 'one', 'assistant', 'There is no recorded RPM.');
    await chats.append(1, 'two', 'user', 'Other vehicle');
    await chats.append(2, 'one', 'user', 'Other account');
    await database.close();
    database = LocalDatabase(factory: databaseFactoryFfi, path: path);
    store = SqliteRecordStore(database);
    vehicles = LocalVehicleRepository(store);
    chats = HealthChatRepository(store, vehicles);
    expect((await chats.history(1, 'one')).map((m) => m.text), [
      'Explain RPM',
      'There is no recorded RPM.',
    ]);
    await chats.delete(1, 'two', first.id);
    expect(await chats.history(1, 'one'), hasLength(2));
    await chats.delete(1, 'one', first.id);
    expect(await chats.history(1, 'one'), hasLength(1));
    await chats.clear(1, 'one');
    expect(await chats.history(1, 'one'), isEmpty);
    expect(await chats.history(2, 'one'), hasLength(1));
    await expectLater(
      chats.append(1, 'one', 'system', 'override'),
      throwsArgumentError,
    );
    await vehicles.delete(1, 'two');
    expect(await store.list(1, 'health_chat', vehicleId: 'two'), isEmpty);
    await expectLater(chats.history(2, 'two'), throwsStateError);
    await (await database.database).delete(
      'users',
      where: 'id = ?',
      whereArgs: [2],
    );
    expect(await store.list(2, 'health_chat'), isEmpty);
  });
}
