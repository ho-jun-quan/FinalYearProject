import '../../core/storage/record_store.dart';
import '../vehicles/vehicles.dart';

class HealthChatMessage {
  const HealthChatMessage({
    required this.id,
    required this.vehicleId,
    required this.role,
    required this.text,
    required this.createdAt,
  });
  final String id;
  final String vehicleId;
  final String role;
  final String text;
  final DateTime createdAt;
  Map<String, Object?> toJson() => {
    'id': id,
    'vehicleId': vehicleId,
    'role': role,
    'text': text,
    'createdAt': createdAt.toUtc().toIso8601String(),
  };
  factory HealthChatMessage.fromJson(Map<String, Object?> row) =>
      HealthChatMessage(
        id: row['id'] as String,
        vehicleId: row['vehicleId'] as String,
        role: row['role'] as String,
        text: row['text'] as String,
        createdAt: DateTime.parse(row['createdAt'] as String),
      );
}

/// Uses the existing SQLite records table and its account/vehicle deletion paths.
class HealthChatRepository {
  HealthChatRepository(this.store, this.vehicles);
  final RecordStore store;
  final VehicleRepository vehicles;
  static final _writeTails = Expando<Future<void>>();
  Future<T> _serialize<T>(Future<T> Function() operation) {
    final previous = _writeTails[store] ?? Future<void>.value();
    final pending = previous.then((_) => operation());
    _writeTails[store] = pending.then<void>((_) {}, onError: (Object _) {});
    return pending;
  }

  Future<void> _check(int owner, String vehicle) async {
    if (!(await vehicles.list(owner))
        .any((v) => v.id == vehicle && v.ownerId == owner)) {
      throw StateError('Vehicle does not belong to this account.');
    }
  }

  Future<List<HealthChatMessage>> history(int owner, String vehicle) async {
    await _check(owner, vehicle);
    final rows =
        (await store.list(owner, 'health_chat', vehicleId: vehicle))
            .map(HealthChatMessage.fromJson)
            .where(
              (m) =>
                  m.vehicleId == vehicle &&
                  {'user', 'assistant'}.contains(m.role),
            )
            .toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return rows;
  }

  Future<HealthChatMessage> append(
    int owner,
    String vehicle,
    String role,
    String text,
  ) => _serialize(() async {
    await _check(owner, vehicle);
    if (!{'user', 'assistant'}.contains(role) ||
        text.trim().isEmpty ||
        text.length > 2000) {
      throw ArgumentError('Invalid bounded chat message.');
    }
    final message = HealthChatMessage(
      id: newRecordId(),
      vehicleId: vehicle,
      role: role,
      text: text.trim(),
      createdAt: DateTime.now(),
    );
    await store.put(
      owner,
      'health_chat',
      message.id,
      message.toJson(),
      vehicleId: vehicle,
    );
    // Retain at most 100 entries; prompt context is bounded separately.
    final all = await history(owner, vehicle);
    for (final old in all.take((all.length - 100).clamp(0, all.length))) {
      await store.remove(owner, 'health_chat', old.id);
    }
    return message;
  });

  Future<void> delete(int owner, String vehicle, String messageId) =>
      _serialize(() async {
        final messages = await history(owner, vehicle);
        if (messages.any((m) => m.id == messageId)) {
          await store.remove(owner, 'health_chat', messageId);
        }
      });

  Future<void> clear(int owner, String vehicle) => _serialize(() async {
    for (final m in await history(owner, vehicle)) {
      await store.remove(owner, 'health_chat', m.id);
    }
  });
}
