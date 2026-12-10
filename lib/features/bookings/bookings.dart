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

bool hasActiveEmergencyAppointment(
  Iterable<Booking> bookings,
  String vehicleId,
) => bookings.any(
  (b) =>
      b.vehicleId == vehicleId &&
      b.emergency &&
      !{
        BookingStatus.draft,
        BookingStatus.denied,
        BookingStatus.completed,
        BookingStatus.cancelled,
      }.contains(b.status),
);

enum WorkshopMode { selected, nearby }

// Retain the original values so saved drafts and appointment history still load.
enum TransportMethod {
  flatbed,
  wheelLift,
  strap,
  ownPower,
  drive,
  workshopTow,
  ownTow,
}

extension EmergencyTransport on TransportMethod {
  bool get isDriving =>
      this == TransportMethod.drive || this == TransportMethod.ownPower;
  TransportMethod get selection => switch (this) {
    TransportMethod.ownPower => TransportMethod.drive,
    TransportMethod.flatbed ||
    TransportMethod.wheelLift ||
    TransportMethod.strap => TransportMethod.ownTow,
    _ => this,
  };
  String get label => switch (this) {
    TransportMethod.drive || TransportMethod.ownPower => 'Drive',
    TransportMethod.workshopTow => 'Workshop Tow',
    TransportMethod.ownTow => 'Own Tow',
    TransportMethod.flatbed => 'Flatbed truck',
    TransportMethod.wheelLift => 'Wheel-lift truck',
    TransportMethod.strap => 'Tow strap',
  };
}

/// A workshop wall time; its fields must not be converted to the device's zone.
String workshopDateText(DateTime value) =>
    '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')} '
    '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';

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
    this.selectedMaintenanceItems = const {},
    this.additionalNotes,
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
    this.locationTransmittedAt,
    this.lastSyncedAt,
    this.remoteStatusText,
    this.submissionPending = false,
    this.serviceChecklist,
    this.emergencyStatus,
    this.bayNumber,
    this.assignedMechanic,
    this.workshopTimeZone,
    this.workshopLocalStart,
    this.appointmentId,
    this.workshopLatitude,
    this.workshopLongitude,
    this.trackingTerminated = false,
    this.towingWaitMinutes = 0,
    this.towingWaitUntil,
  });
  factory Booking.create({
    required String vehicleId,
    required DateTime scheduledAt,
    required String workshopName,
    required Map<String, Object?> customerSnapshot,
    required Map<String, Object?> vehicleSnapshot,
    String notes = '',
    Map<String, String> selectedMaintenanceItems = const {},
    String? additionalNotes,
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
      selectedMaintenanceItems: Map.unmodifiable(selectedMaintenanceItems),
      additionalNotes: additionalNotes,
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
  final Map<String, String> selectedMaintenanceItems;
  final String? additionalNotes;
  final Map<String, Object?> customerSnapshot;
  final Map<String, Object?> vehicleSnapshot;
  final List<String> dtcCodes;
  final Map<String, Object?> telemetrySnapshot;
  final BookingStatus status;
  final bool emergency;
  final WorkshopMode workshopMode;
  final TransportMethod transport;

  /// Arrival estimate, refreshed from OSRM while the emergency journey is active.
  final DateTime? eta;
  final String? appointmentId;
  final double? workshopLatitude;
  final double? workshopLongitude;
  final bool trackingTerminated;
  // Legacy fields retained for historical records only.
  final int towingWaitMinutes;
  final DateTime? towingWaitUntil;
  bool get activeEmergency =>
      emergency &&
      remoteId != null &&
      !submissionPending &&
      !isHistory &&
      status != BookingStatus.draft;
  bool get awaitingArrival =>
      activeEmergency &&
      {BookingStatus.pending, BookingStatus.approved}.contains(status);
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
  final DateTime? locationTransmittedAt;
  final DateTime? lastSyncedAt;
  final String? remoteStatusText;
  final bool submissionPending;
  final Map<String, Object?>? serviceChecklist;
  final String? emergencyStatus;
  final String? bayNumber;
  final String? assignedMechanic;
  final String? workshopTimeZone;
  final DateTime? workshopLocalStart;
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
    Map<String, String>? selectedMaintenanceItems,
    String? additionalNotes,
    String? serviceType,
    Map<String, Object?>? customerSnapshot,
    Map<String, Object?>? vehicleSnapshot,
    List<String>? dtcCodes,
    Map<String, Object?>? telemetrySnapshot,
    BookingStatus? status,
    WorkshopMode? workshopMode,
    TransportMethod? transport,
    DateTime? eta,
    bool clearEta = false,
    bool? locationConsent,
    double? latitude,
    double? longitude,
    bool clearLocation = false,
    String? workshopId,
    String? slotId,
    DateTime? locationRecordedAt,
    bool clearWorkshop = false,
    bool clearSlot = false,
    String? workshopTimeZone,
    DateTime? workshopLocalStart,
    int? towingWaitMinutes,
    DateTime? towingWaitUntil,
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
      selectedMaintenanceItems: Map.unmodifiable(
        selectedMaintenanceItems ?? this.selectedMaintenanceItems,
      ),
      additionalNotes: additionalNotes ?? this.additionalNotes,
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
      appointmentId: appointmentId,
      workshopLatitude: workshopLatitude,
      workshopLongitude: workshopLongitude,
      trackingTerminated: trackingTerminated,
      towingWaitMinutes: towingWaitMinutes ?? this.towingWaitMinutes,
      towingWaitUntil: towingWaitUntil ?? this.towingWaitUntil,
      workshopMode: workshopMode ?? this.workshopMode,
      transport: transport ?? this.transport,
      eta: clearEta ? null : eta ?? this.eta,
      locationConsent: consent,
      latitude: !consent || clearLocation ? null : latitude ?? this.latitude,
      longitude: !consent || clearLocation ? null : longitude ?? this.longitude,
      triggeredByFault: triggeredByFault,
      remoteId: remoteId,
      workshopId: clearWorkshop ? null : workshopId ?? this.workshopId,
      slotId: clearWorkshop || clearSlot ? null : slotId ?? this.slotId,
      remoteVehicleId: remoteVehicleId,
      revision: revision,
      dispatchRecipientCount: dispatchRecipientCount,
      locationRecordedAt: !consent || clearLocation
          ? null
          : locationRecordedAt ?? this.locationRecordedAt,
      locationTransmittedAt: locationTransmittedAt,
      lastSyncedAt: lastSyncedAt,
      remoteStatusText: remoteStatusText,
      submissionPending: submissionPending,
      serviceChecklist: serviceChecklist,
      emergencyStatus: emergencyStatus,
      bayNumber: bayNumber,
      assignedMechanic: assignedMechanic,
      workshopTimeZone: clearWorkshop || clearSlot
          ? null
          : workshopTimeZone ?? this.workshopTimeZone,
      workshopLocalStart: clearWorkshop || clearSlot
          ? null
          : workshopLocalStart ?? this.workshopLocalStart,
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
    'selectedMaintenanceItems': selectedMaintenanceItems,
    'additionalNotes': additionalNotes,
    'customerSnapshot': customerSnapshot,
    'vehicleSnapshot': vehicleSnapshot,
    'dtcCodes': dtcCodes,
    'telemetrySnapshot': telemetrySnapshot,
    'status': status.name,
    'emergency': emergency,
    'workshopMode': workshopMode.name,
    'transport': transport.name,
    'eta': eta?.toUtc().toIso8601String(),
    'appointmentId': appointmentId,
    'workshopLatitude': workshopLatitude,
    'workshopLongitude': workshopLongitude,
    'trackingTerminated': trackingTerminated,
    'towingWaitMinutes': towingWaitMinutes,
    'towingWaitUntil': towingWaitUntil?.toUtc().toIso8601String(),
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
    'locationRecordedAt': locationConsent
        ? locationRecordedAt?.toUtc().toIso8601String()
        : null,
    'locationTransmittedAt': locationTransmittedAt?.toUtc().toIso8601String(),
    'lastSyncedAt': lastSyncedAt?.toUtc().toIso8601String(),
    'remoteStatusText': remoteStatusText,
    'submissionPending': submissionPending,
    'serviceChecklist': serviceChecklist,
    'emergencyStatus': emergencyStatus,
    'bayNumber': bayNumber,
    'assignedMechanic': assignedMechanic,
    'workshopTimeZone': workshopTimeZone,
    'workshopLocalStart': workshopLocalStart?.toIso8601String(),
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
      selectedMaintenanceItems: Map<String, String>.from(
        json['selectedMaintenanceItems'] as Map? ?? const {},
      ),
      additionalNotes: json['additionalNotes'] as String?,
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
      appointmentId: json['appointmentId'] as String?,
      workshopLatitude: (json['workshopLatitude'] as num?)?.toDouble(),
      workshopLongitude: (json['workshopLongitude'] as num?)?.toDouble(),
      trackingTerminated: json['trackingTerminated'] == true,
      towingWaitMinutes: (json['towingWaitMinutes'] as num?)?.toInt() ?? 0,
      towingWaitUntil: DateTime.tryParse(
        json['towingWaitUntil'] as String? ?? '',
      ),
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
      locationTransmittedAt: DateTime.tryParse(
        json['locationTransmittedAt'] as String? ?? '',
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
      workshopTimeZone: json['workshopTimeZone'] as String?,
      workshopLocalStart: DateTime.tryParse(
        json['workshopLocalStart'] as String? ?? '',
      ),
    );
  }
}

abstract interface class BookingRepository {
  Future<List<Booking>> list(int ownerId, {String? vehicleId});
  Future<void> save(int ownerId, Booking booking);
  Future<void> cancel(int ownerId, String id);
  Future<void> deleteDraft(int ownerId, String id);
}

abstract interface class EmergencyJourneyRepository {
  Future<Booking> updateEmergencyJourney(
    int ownerId,
    Booking booking, {
    DateTime? eta,
    int? towingWaitMinutes,
    bool? locationConsent,
    bool trackingTerminated = false,
  });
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
    // An emergency draft can precede GPS permission or workshop acceptance.
    // Unknown arrival times stay empty until a route can be calculated.
    if (booking.customerSnapshot.isEmpty || booking.vehicleSnapshot.isEmpty) {
      throw ArgumentError('Customer and vehicle details are required.');
    }
    if (booking.locationConsent &&
        (booking.latitude != null || booking.longitude != null)) {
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
    } else if (!booking.locationConsent &&
        (booking.latitude != null || booking.longitude != null)) {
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
    this.isFavourite = false,
    this.openingTime = '09:00',
    this.closingTime = '18:00',
    this.slotCapacity = 2,
    this.timeZone = 'Asia/Kuala_Lumpur',
  });
  final String id;
  final String name;
  final String address;
  final double? latitude;
  final double? longitude;
  final double? distanceKm;
  final bool isFavourite;
  final String openingTime;
  final String closingTime;
  final int slotCapacity;
  final String timeZone;
}

class WorkshopSlot {
  const WorkshopSlot({
    required this.id,
    required this.workshopId,
    required this.startsAt,
    required this.endsAt,
    required this.available,
    this.capacity,
    this.isPast = false,
    this.timeZone = 'Asia/Kuala_Lumpur',
    this.localStartsAt,
    this.localEndsAt,
    this.utcOffsetMinutes,
    this.scheduleDay,
  });
  final String id;
  final String workshopId;
  final DateTime startsAt;
  final DateTime endsAt;
  final int available;
  final int? capacity;
  final bool isPast;
  final String timeZone;
  final DateTime? localStartsAt;
  final DateTime? localEndsAt;
  final int? utcOffsetMinutes;
  final DateTime? scheduleDay;
  bool get selectable =>
      available > 0 && !isPast && startsAt.isAfter(DateTime.now());
  String get timeZoneLabel {
    final offset = utcOffsetMinutes;
    if (offset == null) return timeZone;
    final minutes = offset.abs();
    return '$timeZone (UTC${offset < 0 ? '-' : '+'}${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')})';
  }
}

/// Workshop calendar dates are separate from device-local instants. An existing
/// booking may be excluded from counts while the customer reschedules it.
abstract interface class ServiceSlotRepository {
  Future<WorkshopSlotDay> serviceSlots(
    int ownerId,
    String workshopId, {
    DateTime? day,
    DateTime? initialStart,
    String? bookingId,
  });
}

class WorkshopSlotDay {
  const WorkshopSlotDay({
    required this.day,
    required this.timeZone,
    required this.slots,
  });
  final DateTime day;
  final String timeZone;
  final List<WorkshopSlot> slots;
}

/// Availability could not be checked; no booking request was sent or queued.
class BookingNotSubmittedException implements Exception {
  const BookingNotSubmittedException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract interface class PortalBookingRepository {
  Future<List<Workshop>> workshops(
    int ownerId, {
    double? latitude,
    double? longitude,
    double? radiusKm,
  });
  Future<void> setWorkshopFavourite(
    int ownerId,
    String workshopId,
    bool favourite,
  );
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
