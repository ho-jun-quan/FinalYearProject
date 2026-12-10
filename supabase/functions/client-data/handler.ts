export interface DataBackend {
  authenticate(token: string): Promise<string>;
  read(actor: string, action: 'snapshot' | 'archived'): Promise<unknown>;
  write(actor: string, requestId: string, record: Record<string, unknown>): Promise<unknown>;
}

const headers = {
  'Content-Type': 'application/json', 'Cache-Control': 'no-store',
  'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization,apikey,content-type',
  'Access-Control-Allow-Methods': 'POST,OPTIONS',
};
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
function check(ok: boolean): asserts ok { if (!ok) throw new Error('invalid_data'); }
function object(value: unknown): Record<string, unknown> {
  check(!!value && typeof value === 'object' && !Array.isArray(value));
  return value as Record<string, unknown>;
}
function string(value: unknown, max: number, empty = false): boolean {
  return typeof value === 'string' && (empty || value.trim().length > 0) && value.length <= max;
}
function integer(value: unknown, max = 2147483647): boolean {
  return Number.isInteger(value) && Number(value) >= 0 && Number(value) <= max;
}
function date(value: unknown): boolean {
  return typeof value === 'string' && value.length <= 40 && Number.isFinite(Date.parse(value));
}
const fields: Record<string, string[]> = {
  vehicle: ['id', 'plate', 'make', 'model', 'year', 'mileage', 'mileageFractionKm', 'mileageEstimated', 'odometerRevision'],
  interval: ['id', 'vehicleId', 'name', 'kmInterval', 'daysInterval', 'baselineMileage', 'baselineDate', 'remarks'],
  serviceRecord: ['id', 'vehicleId', 'intervalId', 'name', 'mileage', 'performedAt', 'notes', 'remarks'],
  telemetry: ['id', 'vehicleId', 'metric', 'value', 'unit', 'timestamp'],
  dtc: ['id', 'vehicleId', 'codes', 'timestamp'],
  dtcResolution: ['id', 'vehicleId', 'code', 'timestamp', 'faultTimestamp', 'ecuCleared'],
};
function validateRecord(raw: unknown): Record<string, unknown> {
  const r = object(raw);
  check(Object.keys(r).every(k => ['kind', 'id', 'vehicleId', 'data', 'deleted', 'expectedVersion'].includes(k)));
  check(typeof r.kind === 'string' && Object.hasOwn(fields, r.kind));
  check(string(r.id, 256) && string(r.vehicleId, 128) && typeof r.deleted === 'boolean');
  check(r.expectedVersion == null || typeof r.expectedVersion === 'string' && /^[a-f0-9]{32}$/.test(r.expectedVersion));
  if (r.deleted) { check(['vehicle', 'interval'].includes(String(r.kind))); return r; }
  const b = object(r.data);
  check(Object.keys(b).every(k => fields[String(r.kind)].includes(k)));
  if (r.kind === 'vehicle') {
    check(r.id === r.vehicleId && string(b.plate, 32) && string(b.make, 80) && string(b.model, 80));
    check(integer(b.year, new Date().getUTCFullYear() + 1) && Number(b.year) >= 1886 && integer(b.mileage));
    check(typeof b.mileageFractionKm === 'number' && Number.isFinite(b.mileageFractionKm) && b.mileageFractionKm >= 0 && b.mileageFractionKm < 1);
    check(typeof b.mileageEstimated === 'boolean' && integer(b.odometerRevision));
  } else if (r.kind === 'interval') {
    check(string(b.name, 160) && integer(b.kmInterval) && integer(b.daysInterval) && Number(b.kmInterval) + Number(b.daysInterval) > 0);
    check(integer(b.baselineMileage) && date(b.baselineDate) && string(b.remarks, 4000, true));
  } else if (r.kind === 'serviceRecord') {
    check(string(b.name, 160) && string(b.intervalId, 128) && integer(b.mileage) && date(b.performedAt));
    check(string(b.notes, 4000, true) && string(b.remarks, 4000, true));
  } else if (r.kind === 'telemetry') {
    check(string(b.metric, 80) && typeof b.value === 'number' && Number.isFinite(b.value) && string(b.unit, 40, true) && date(b.timestamp));
  } else if (r.kind === 'dtcResolution') {
    check(typeof b.code === 'string' && /^[PCBU][0-3][0-9A-F]{3}$/.test(b.code));
    check(date(b.timestamp) && date(b.faultTimestamp) && typeof b.ecuCleared === 'boolean');
  } else {
    check(Array.isArray(b.codes) && b.codes.length <= 64 && b.codes.every(c => typeof c === 'string' && /^[PCBU][0-3][0-9A-F]{3}$/.test(c)) && date(b.timestamp));
  }
  return r;
}

export function createDataHandler(backend: DataBackend) {
  return async (req: Request): Promise<Response> => {
    const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), {status, headers});
    if (req.method === 'OPTIONS') return new Response(null, {status: 204, headers});
    if (req.method !== 'POST') return reply({error: {code: 'invalid_data'}}, 405);
    try {
      const token = /^Bearer\s+(\S+)$/i.exec(req.headers.get('authorization') ?? '')?.[1];
      if (!token) throw new Error('invalid_session');
      const actor = await backend.authenticate(token);
      const reader = req.body?.getReader(); check(!!reader);
      let size = 0; const parts: Uint8Array[] = [];
      while (true) {
        const {done, value} = await reader.read(); if (done) break;
        size += value.length; if (size > 32768) { await reader.cancel(); throw new Error('invalid_data'); }
        parts.push(value);
      }
      const bytes = new Uint8Array(size); let offset = 0;
      for (const part of parts) { bytes.set(part, offset); offset += part.length; }
      const body = object(JSON.parse(new TextDecoder().decode(bytes)));
      if (body.action === 'snapshot' || body.action === 'archived') {
        check(Object.keys(body).length === 1);
        return reply(await backend.read(actor, body.action));
      }
      check(body.action === 'write' && Object.keys(body).every(k => ['action', 'requestId', 'record'].includes(k)));
      check(typeof body.requestId === 'string' && uuid.test(body.requestId));
      return reply(await backend.write(actor, body.requestId, validateRecord(body.record)));
    } catch (error) {
      const raw = error instanceof SyntaxError ? 'invalid_data' : error instanceof Error ? error.message : '';
      const code = ['invalid_session', 'account_inactive', 'legacy_account_link_required', 'data_conflict', 'idempotency_conflict',
        'vehicle_ownership_conflict', 'vehicle_not_found', 'invalid_data', 'schema_setup_required'].includes(raw) ? raw : 'account_service_error';
      return reply({error: {code}}, code === 'invalid_session' ? 401 : code === 'account_inactive' ? 403 :
        ['data_conflict', 'idempotency_conflict', 'vehicle_ownership_conflict'].includes(code) ? 409 :
        ['schema_setup_required', 'account_service_error'].includes(code) ? 503 : 400);
    }
  };
}
