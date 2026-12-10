type Json = Record<string, unknown>;

/** Customers may only move a regular appointment's reservation. */
export function appointmentAmendment(original: Json, incoming: Json): Json {
  if (incoming.vehicleId !== original.vehicleId) {
    throw new Error('vehicle_ownership_conflict');
  }
  return {
    ...original,
    scheduledAt: incoming.scheduledAt,
    workshopId: incoming.workshopId,
    slotId: incoming.slotId,
  };
}
