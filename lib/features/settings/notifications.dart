import '../../core/storage/record_store.dart';
import '../vehicles/vehicles.dart';
import '../maintenance/maintenance.dart';
import '../diagnostics/dtc_presentation.dart';
import '../../l10n/diagnostic_localization.dart';
import '../../l10n/locale_controller.dart';

class AppNotification {
  const AppNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.createdAt,
    this.read = false,
    this.vehicleId,
    this.dedupeKey,
    this.severe = false,
    this.type = 'general',
    this.messageData = const {},
  });
  factory AppNotification.create({
    required String title,
    required String body,
    String? vehicleId,
    String? dedupeKey,
    bool severe = false,
    String type = 'general',
    Map<String, Object?> messageData = const {},
  }) => AppNotification(
    id: newRecordId(),
    title: title,
    body: body,
    createdAt: DateTime.now(),
    vehicleId: vehicleId,
    dedupeKey: dedupeKey,
    severe: severe,
    type: type,
    messageData: messageData,
  );
  final String id;
  final String title;
  final String body;
  final DateTime createdAt;
  final bool read;
  final String? vehicleId;
  final String? dedupeKey;
  final bool severe;
  final String type;
  final Map<String, Object?> messageData;
  bool get isFault =>
      type == 'fault' ||
      severe ||
      title.startsWith('Critical fault warning') ||
      RegExp(r'\b[PCBU][0-3][0-9A-F]{3}\b').hasMatch(body);
  String get displayBody => isFault
      ? localizedDiagnostic(
          dtcSummaryText(
            body,
            critical: severe || title.startsWith('Critical fault warning'),
          ),
        )
      : type == 'maintenance' && messageData['plate'] is String
      ? messageData['due'] == true
            ? CarCareLocale.messages.maintenanceDueBody(
                messageData['plate'] as String,
              )
            : CarCareLocale.messages.maintenanceSoonBody(
                messageData['plate'] as String,
              )
      : body;
  String get displayTitle => isFault
      ? CarCareLocale.text(dtcSummaryTitle(title))
      : type == 'maintenance' && messageData['name'] is String
      ? CarCareLocale.messages.maintenanceTitle(
          messageData['name'] as String,
          CarCareLocale.text(
            messageData['due'] == true ? 'Service due' : 'Due soon',
          ),
        )
      : title;
  AppNotification copyWith({bool? read}) => AppNotification(
    id: id,
    title: title,
    body: body,
    createdAt: createdAt,
    read: read ?? this.read,
    vehicleId: vehicleId,
    dedupeKey: dedupeKey,
    severe: severe,
    type: type,
    messageData: messageData,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'body': body,
    'createdAt': createdAt.toIso8601String(),
    'read': read,
    'vehicleId': vehicleId,
    'dedupeKey': dedupeKey,
    'severe': severe,
    'type': type,
    'messageData': messageData,
  };
  factory AppNotification.fromJson(Map<String, Object?> json) =>
      AppNotification(
        id: json['id'] as String,
        title: json['title'] as String,
        body: json['body'] as String,
        createdAt: DateTime.parse(json['createdAt'] as String),
        read: json['read'] == true,
        vehicleId: json['vehicleId'] as String?,
        dedupeKey: json['dedupeKey'] as String?,
        severe: json['severe'] == true,
        type: json['type'] as String? ?? 'general',
        messageData: Map<String, Object?>.from(
          json['messageData'] as Map? ?? const {},
        ),
      );
}

abstract interface class NotificationRepository {
  Future<List<AppNotification>> list(int ownerId);
  Future<bool> add(int ownerId, AppNotification notification);
  Future<void> markRead(int ownerId, String id);
  Future<void> clear(int ownerId);
}

class LocalNotificationRepository implements NotificationRepository {
  LocalNotificationRepository(this.store);
  final RecordStore store;
  @override
  Future<List<AppNotification>> list(int ownerId) async {
    final result = (await store.list(
      ownerId,
      'notification',
    )).map(AppNotification.fromJson).toList();
    result.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return result;
  }

  @override
  Future<bool> add(int ownerId, AppNotification notification) async {
    if (notification.title.trim().isEmpty || notification.body.trim().isEmpty) {
      throw ArgumentError('Notification title and message are required.');
    }
    if (notification.vehicleId != null &&
        !(await LocalVehicleRepository(store).list(ownerId))
            .any((item) => item.id == notification.vehicleId)) {
      throw StateError('Notification vehicle is not in this account.');
    }
    final existing = await list(ownerId);
    if (existing.any(
      (item) =>
          item.id == notification.id ||
          notification.dedupeKey != null &&
              item.dedupeKey == notification.dedupeKey,
    )) {
      return false;
    }
    await store.put(
      ownerId,
      'notification',
      notification.id,
      notification.toJson(),
      vehicleId: notification.vehicleId,
    );
    return true;
  }

  @override
  Future<void> markRead(int ownerId, String id) async {
    final matches = (await list(ownerId))
        .where((item) => item.id == id)
        .toList();
    if (matches.isEmpty) {
      throw StateError('Notification not found in this account.');
    }
    final item = matches.single.copyWith(read: true);
    await store.put(
      ownerId,
      'notification',
      id,
      item.toJson(),
      vehicleId: item.vehicleId,
    );
  }

  @override
  Future<void> clear(int ownerId) async {
    for (final item in await list(ownerId)) {
      await store.remove(ownerId, 'notification', item.id);
    }
  }

  /// Call on resume and whenever the manually maintained odometer changes.
  /// Keys include the baseline, so a recorded service enables the next reminder.
  Future<List<AppNotification>> checkMaintenance(
    int ownerId,
    Vehicle vehicle,
    List<MaintenanceInterval> intervals, {
    DateTime? now,
  }) async {
    final added = <AppNotification>[];
    for (final interval in intervals) {
      if (interval.vehicleId != vehicle.id) continue;
      final status = interval.status(vehicle.mileage, now: now);
      if (!status.due && !status.dueSoon) continue;
      final item = AppNotification.create(
        title: '${interval.name}: ${status.label}',
        body:
            '${vehicle.plate}: service ${status.due ? 'is due' : 'is approaching'}. Check your mileage and service date.',
        vehicleId: vehicle.id,
        type: 'maintenance',
        messageData: {
          'name': interval.name,
          'plate': vehicle.plate,
          'due': status.due,
        },
        dedupeKey:
            'maintenance:${vehicle.id}:${interval.id}:${interval.baselineDate.toIso8601String()}:${interval.baselineMileage}:${status.due ? 'due' : 'soon'}',
      );
      if (await add(ownerId, item)) added.add(item);
    }
    return added;
  }
}
