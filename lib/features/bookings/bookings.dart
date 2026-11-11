import '../../core/storage/record_store.dart';
import '../vehicles/vehicles.dart';

enum BookingStatus {
  draft,
  pending,
  approved,
  denied,
  inProgress,
  onHold,
  completed,
  cancelled,
}

enum WorkshopMode { selected, nearby }

enum TransportMethod { flatbed, wheelLift, strap, ownPower }

class Booking {
  const Booking({
    required this.id,
    required this.vehicleId,
    required this.scheduledAt,
    required this.createdAt,
    required this.updatedAt,
    required this.workshopName,
    required this.customerSnapshot,
    required this.vehicleSnapshot,
    this.notes = '',
    this.serviceType = 'Routine maintenance',
    this.dtcCodes = const [],
    this.telemetrySnapshot = const {},
    this.status = BookingStatus.draft,
    this.emergency = false,
    this.workshopMode = WorkshopMode.selected,
    this.transport = TransportMethod.flatbed,
    this.eta,
    this.locationConsent = false,
    this.latitude,
    this.longitude,
    this.triggeredByFault = false,
    this.remoteId,
    this.workshopId,
    this.slotId,
    this.remoteVehicleId,
    this.revision = 0,
    this.dispatchRecipientCount = 0,
    this.locationRecordedAt,
    this.lastSyncedAt,
    this.remoteStatusText,
    this.submissionPending = false,
    this.serviceChecklist,
    this.emergencyStatus,
    this.bayNumber,
    this.assignedMechanic,
  });
  factory Booking.create({
    required String vehicleId,
    required DateTime scheduledAt,
    required String workshopName,
    required Map<String, Object?> customerSnapshot,
    required Map<String, Object?> vehicleSnapshot,
    String notes = '',
    String serviceType = 'Routine maintenance',
    List<String> dtcCodes = const [],
    Map<String, Object?> telemetrySnapshot = const {},
    bool emergency = false,
    WorkshopMode workshopMode = WorkshopMode.selected,
    TransportMethod transport = TransportMethod.flatbed,
    DateTime? eta,
    bool locationConsent = false,
    double? latitude,
    double? longitude,
    bool triggeredByFault = false,
  }) {
    final now = DateTime.now();
    return Booking(
      id: newRecordId(),
      vehicleId: vehicleId,
      scheduledAt: scheduledAt,
      createdAt: now,
      updatedAt: now,
      workshopName: workshopName.trim(),
      customerSnapshot: Map.unmodifiable(customerSnapshot),
      vehicleSnapshot: Map.unmodifiable(vehicleSnapshot),
      notes: notes.trim(),
      serviceType: serviceType,
      dtcCodes: List.unmodifiable(dtcCodes),
      telemetrySnapshot: Map.unmodifiable(telemetrySnapshot),
      emergency: emergency,
      workshopMode: workshopMode,
      transport: transport,
      eta: eta,
      locationConsent: locationConsent,
      latitude: locationConsent ? latitude : null,
      longitude: locationConsent ? longitude : null,
      triggeredByFault: triggeredByFault,
    );
  }
  final String id;
  final String vehicleId;
  final DateTime scheduledAt;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String workshopName;
  final String serviceType;
  final String notes;
  final Map<String, Object?> customerSnapshot;
  final Map<String, Object?> vehicleSnapshot;
  final List<String> dtcCodes;
  final Map<String, Object?> telemetrySnapshot;
  final BookingStatus status;
  final bool emergency;
  final WorkshopMode workshopMode;
  final TransportMethod transport;

  /// User-provided estimate; it is not an ETA returned by a dispatcher.
  final DateTime? eta;
  final bool locationConsent;
  final double? latitude;
  final double? longitude;
  final bool triggeredByFault;
  final String? remoteId;
  final String? workshopId;
  final String? slotId;
  final String? remoteVehicleId;
  final int revision;
  final int dispatchRecipientCount;
  final DateTime? locationRecordedAt;
  final DateTime? lastSyncedAt;
  final String? remoteStatusText;
  final bool submissionPending;
  final Map<String, Object?>? serviceChecklist;
  final String? emergencyStatus;
  final String? bayNumber;
  final String? assignedMechanic;
  bool get modifiable =>
      !submissionPending &&
      remoteId != null &&
      !emergency &&
      {BookingStatus.pending, BookingStatus.approved}.contains(status);
  bool get cancellable =>
      !submissionPending &&
      (editable ||
          remoteId != null &&
              {BookingStatus.pending, BookingStatus.approved}.contains(status));
  bool get localOnly => remoteId == null;
  bool get editable =>
      status == BookingStatus.draft && localOnly && !submissionPending;
  bool get isHistory =>
      status == BookingStatus.completed ||
      status == BookingStatus.cancelled ||
      status == BookingStatus.denied;
  String get statusLabel => submissionPending
      ? 'Awaiting server confirmation'
      : localOnly && status == BookingStatus.draft
      ? 'Local draft · not sent'
      : localOnly && status == BookingStatus.cancelled
      ? 'Cancelled locally · not sent'
      : switch (status) {
          BookingStatus.inProgress => 'In progress',
          BookingStatus.onHold => 'On hold (missing parts)',
          _ => status.name[0].toUpperCase() + status.name.substring(1),
        };

  Booking copyWith({
    DateTime? scheduledAt,
    String? workshopName,
    String? notes,
    String? serviceType,
    Map<String, Object?>? customerSnapshot,
    Map<String, Object?>? vehicleSnapshot,
    List<String>? dtcCodes,
    Map<String, Object?>? telemetrySnapshot,
    BookingStatus? status,
    WorkshopMode? workshopMode,
    TransportMethod? transport,
    DateTime? eta,
    bool? locationConsent,
    double? latitude,
    double? longitude,
    bool clearLocation = false,
    String? workshopId,
    String? slotId,
    DateTime? locationRecordedAt,
    bool clearWorkshop = false,
  }) {
    final consent = locationConsent ?? this.locationConsent;
    return Booking(
      id: id,
      vehicleId: vehicleId,
      scheduledAt: scheduledAt ?? this.scheduledAt,
      createdAt: createdAt,
      updatedAt: DateTime.now(),
      workshopName: workshopName ?? this.workshopName,
      notes: notes ?? this.notes,
      serviceType: serviceType ?? this.serviceType,
      customerSnapshot: Map.unmodifiable(
        customerSnapshot ?? this.customerSnapshot,
      ),
      vehicleSnapshot: Map.unmodifiable(
        vehicleSnapshot ?? this.vehicleSnapshot,
      ),
      dtcCodes: List.unmodifiable(dtcCodes ?? this.dtcCodes),
      telemetrySnapshot: Map.unmodifiable(
        telemetrySnapshot ?? this.telemetrySnapshot,
      ),
      status: status ?? this.status,
      emergency: emergency,
      workshopMode: workshopMode ?? this.workshopMode,
      transport: transport ?? this.transport,
      eta: eta ?? this.eta,
      locationConsent: consent,
      latitude: !consent || clearLocation ? null : latitude ?? this.latitude,
      longitude: !consent || clearLocation ? null : longitude ?? this.longitude,
      triggeredByFault: triggeredByFault,
      remoteId: remoteId,
      workshopId: clearWorkshop ? null : workshopId ?? this.workshopId,
      slotId: clearWorkshop ? null : slotId ?? this.slotId,
      remoteVehicleId: remoteVehicleId,
      revision: revision,
      dispatchRecipientCount: dispatchRecipientCount,
      locationRecordedAt: locationRecordedAt ?? this.locationRecordedAt,
      lastSyncedAt: lastSyncedAt,
      remoteStatusText: remoteStatusText,
      submissionPending: submissionPending,
      serviceChecklist: serviceChecklist,
      emergencyStatus: emergencyStatus,
      bayNumber: bayNumber,
      assignedMechanic: assignedMechanic,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'vehicleId': vehicleId,
    'scheduledAt': scheduledAt.toUtc().toIso8601String(),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'workshopName': workshopName,
    'serviceType': serviceType,
    'notes': notes,
    'customerSnapshot': customerSnapshot,
    'vehicleSnapshot': vehicleSnapshot,
    'dtcCodes': dtcCodes,
    'telemetrySnapshot': telemetrySnapshot,
    'status': status.name,
    'emergency': emergency,
    'workshopMode': workshopMode.name,
    'transport': transport.name,
    'eta': eta?.toUtc().toIso8601String(),
    'locationConsent': locationConsent,
    'latitude': locationConsent ? latitude : null,
    'longitude': locationConsent ? longitude : null,
    'triggeredByFault': triggeredByFault,
    'remoteId': remoteId,
    'workshopId': workshopId,
    'slotId': slotId,
    'remoteVehicleId': remoteVehicleId,
    'revision': revision,
    'dispatchRecipientCount': dispatchRecipientCount,
    'locationRecordedAt': locationRecordedAt?.toUtc().toIso8601String(),
    'lastSyncedAt': lastSyncedAt?.toUtc().toIso8601String(),
    'remoteStatusText': remoteStatusText,
    'submissionPending': submissionPending,
    'serviceChecklist': serviceChecklist,
    'emergencyStatus': emergencyStatus,
    'bayNumber': bayNumber,
    'assignedMechanic': assignedMechanic,
  };
  factory Booking.fromJson(Map<String, Object?> json) {
    final consent = json['locationConsent'] == true;
    return Booking(
      id: json['id'] as String,
      vehicleId: json['vehicleId'] as String,
      scheduledAt: DateTime.parse(json['scheduledAt'] as String).toLocal(),
      createdAt: DateTime.parse(json['createdAt'] as String).toLocal(),
      updatedAt: DateTime.parse(json['updatedAt'] as String).toLocal(),
      workshopName: json['workshopName'] as String,
      serviceType: json['serviceType'] as String? ?? 'Routine maintenance',
      notes: json['notes'] as String? ?? '',
      customerSnapshot: Map<String, Object?>.from(
        json['customerSnapshot'] as Map,
      ),
      vehicleSnapshot: Map<String, Object?>.from(
        json['vehicleSnapshot'] as Map,
      ),
      dtcCodes: List<String>.from(json['dtcCodes'] as List? ?? const []),
      telemetrySnapshot: Map<String, Object?>.from(
        json['telemetrySnapshot'] as Map? ?? {},
      ),
      status: BookingStatus.values.byName(json['status'] as String),
      emergency: json['emergency'] == true,
      workshopMode: WorkshopMode.values.byName(
        json['workshopMode'] as String? ?? 'selected',
      ),
      transport: TransportMethod.values.byName(
        json['transport'] as String? ?? 'flatbed',
      ),
      eta: json['eta'] == null
          ? null
          : DateTime.parse(json['eta'] as String).toLocal(),
      locationConsent: consent,
      latitude: consent ? (json['latitude'] as num?)?.toDouble() : null,
      longitude: consent ? (json['longitude'] as num?)?.toDouble() : null,
      triggeredByFault: json['triggeredByFault'] == true,
      remoteId: json['remoteId'] as String?,
      workshopId: json['workshopId'] as String?,
      slotId: json['slotId'] as String?,
      remoteVehicleId: json['remoteVehicleId'] as String?,
      revision: (json['revision'] as num?)?.toInt() ?? 0,
      dispatchRecipientCount:
          (json['dispatchRecipientCount'] as num?)?.toInt() ?? 0,
      locationRecordedAt: DateTime.tryParse(
        json['locationRecordedAt'] as String? ?? '',
      ),
      lastSyncedAt: DateTime.tryParse(json['lastSyncedAt'] as String? ?? ''),
      remoteStatusText: json['remoteStatusText'] as String?,
      submissionPending: json['submissionPending'] == true,
      serviceChecklist: json['serviceChecklist'] is Map
          ? Map<String, Object?>.from(json['serviceChecklist'] as Map)
          : null,
      emergencyStatus: json['emergencyStatus'] as String?,
      bayNumber: json['bayNumber'] as String?,
      assignedMechanic: json['assignedMechanic'] as String?,
    );
  }
}

abstract interface class BookingRepository {
  Future<List<Booking>> list(int ownerId, {String? vehicleId});
  Future<void> save(int ownerId, Booking booking);
  Future<void> cancel(int ownerId, String id);
  Future<void> deleteDraft(int ownerId, String id);
}

class LocalBookingRepository implements BookingRepository {
  LocalBookingRepository(this.store);
  final RecordStore store;
  @override
  Future<List<Booking>> list(int ownerId, {String? vehicleId}) async {
    final result = (await store.list(
      ownerId,
      'booking',
      vehicleId: vehicleId,
    )).map(Booking.fromJson).toList();
    result.sort((a, b) => b.scheduledAt.compareTo(a.scheduledAt));
    return result;
  }

  @override
  Future<void> save(int ownerId, Booking booking) async {
    final vehicles = await LocalVehicleRepository(store).list(ownerId);
    if (!vehicles.any((vehicle) => vehicle.id == booking.vehicleId)) {
      throw StateError('Select a vehicle belonging to this account.');
    }
    final existing = (await list(ownerId))
        .where((item) => item.id == booking.id)
        .toList();
    if (!booking.editable ||
        (existing.isNotEmpty && !existing.single.editable)) {
      throw StateError(
        'Only local drafts can be edited. Workshop statuses require a connected portal.',
      );
    }
    if (booking.workshopName.trim().isEmpty ||
        booking.serviceType.trim().isEmpty) {
      throw ArgumentError('Enter workshop details and the requested service.');
    }
    if (!booking.emergency && !booking.scheduledAt.isAfter(DateTime.now())) {
      throw ArgumentError('Choose a future appointment date and time.');
    }
    if (booking.emergency &&
        (booking.eta == null || !booking.eta!.isAfter(DateTime.now()))) {
      throw ArgumentError(
        'Choose a future estimated arrival time for the emergency draft.',
      );
    }
    if (booking.customerSnapshot.isEmpty || booking.vehicleSnapshot.isEmpty) {
      throw ArgumentError('Customer and vehicle details are required.');
    }
    if (booking.locationConsent) {
      final lat = booking.latitude;
      final lon = booking.longitude;
      if (lat == null ||
          lon == null ||
          !lat.isFinite ||
          !lon.isFinite ||
          lat.abs() > 90 ||
          lon.abs() > 180) {
        throw ArgumentError('Enter a valid GPS location.');
      }
    } else if (booking.latitude != null || booking.longitude != null) {
      throw ArgumentError('Location sharing requires consent.');
    }
    await store.put(
      ownerId,
      'booking',
      booking.id,
      booking.toJson(),
      vehicleId: booking.vehicleId,
    );
  }

  @override
  Future<void> cancel(int ownerId, String id) async {
    final matches = (await list(ownerId))
        .where((item) => item.id == id)
        .toList();
    if (matches.isEmpty) throw StateError('Booking not found in this account.');
    final booking = matches.single;
    if (!booking.editable) {
      throw StateError(
        'Only a local draft can be cancelled locally. Portal cancellation is unavailable.',
      );
    }
    final cancelled = booking.copyWith(status: BookingStatus.cancelled);
    await store.put(
      ownerId,
      'booking',
      id,
      cancelled.toJson(),
      vehicleId: booking.vehicleId,
    );
  }

  @override
  Future<void> deleteDraft(int ownerId, String id) async {
    final matches = (await list(ownerId))
        .where((item) => item.id == id)
        .toList();
    if (matches.isEmpty || !matches.single.editable) {
      throw StateError('Only an existing local draft can be deleted.');
    }
    await store.remove(ownerId, 'booking', id);
  }
}

class Workshop {
  const Workshop({
    required this.id,
    required this.name,
    required this.address,
    this.latitude,
    this.longitude,
    this.distanceKm,
  });
  final String id;
  final String name;
  final String address;
  final double? latitude;
  final double? longitude;
  final double? distanceKm;
}

class WorkshopSlot {
  const WorkshopSlot({
    required this.id,
    required this.workshopId,
    required this.startsAt,
    required this.endsAt,
    required this.available,
  });
  final String id;
  final String workshopId;
  final DateTime startsAt;
  final DateTime endsAt;
  final int available;
}

abstract interface class PortalBookingRepository {
  Future<List<Workshop>> workshops(
    int ownerId, {
    double? latitude,
    double? longitude,
    double radiusKm = 25,
  });
  Future<List<WorkshopSlot>> availableSlots(
    int ownerId,
    String workshopId, {
    DateTime? from,
  });
  Future<Booking> submit(int ownerId, Booking draft);
  Future<Booking> updateBooking(int ownerId, Booking booking);
  Future<List<Booking>> refreshBookings(int ownerId, {String? vehicleId});
  Future<Booking> retryPending(int ownerId, Booking booking);
}

class WorkshopPortalUnavailable implements Exception {
  const WorkshopPortalUnavailable();
  @override
  String toString() =>
      'Online Workshop Portal is not configured. Your draft is stored only on this device; no workshop or dispatcher has received it.';
}

/// Task 3 can replace this adapter without changing draft/domain/UI logic.
abstract interface class WorkshopPortalAdapter {
  bool get isConfigured;
  Future<List<Workshop>> workshops({double? latitude, double? longitude});
  Future<Booking> submit(Booking draft);
  Future<List<Booking>> fetchBookings(int ownerId);
  Future<void> cancelBooking(String remoteId);
}

class UnavailableWorkshopPortalAdapter implements WorkshopPortalAdapter {
  const UnavailableWorkshopPortalAdapter();
  @override
  bool get isConfigured => false;
  @override
  Future<List<Workshop>> workshops({
    double? latitude,
    double? longitude,
  }) async => throw const WorkshopPortalUnavailable();
  @override
  Future<Booking> submit(Booking draft) async =>
      throw const WorkshopPortalUnavailable();
  @override
  Future<List<Booking>> fetchBookings(int ownerId) async =>
      throw const WorkshopPortalUnavailable();
  @override
  Future<void> cancelBooking(String remoteId) async =>
      throw const WorkshopPortalUnavailable();
}
