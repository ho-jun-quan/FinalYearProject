type Json = Record<string, unknown>;

/** An offered/withdrawn broadcast is not authorization to read GPS. */
export function workshopDossier(dossier: Json, assigned: unknown, recipient: unknown): Json {
  if (typeof assigned === 'string' && assigned === recipient) return dossier;
  const safe = {...dossier};
  for (const field of ['latitude','longitude','locationRecordedAt','locationTransmittedAt']) delete safe[field];
  return safe;
}
