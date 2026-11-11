'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { TARGETS, PASSWORD_FLAG, VECTOR_PROBE, RuntimeFixError, makePlan, buildReplacement, repairContainer, main } = require('./configure_local_supabase.cjs');
const secret = 'fixture-secret-never-print';
function fixture(target = TARGETS[0]) {
  return { Id: 'abcdef1234567890', Image: 'sha256:exact-image', Name: '/' + target.name, RestartCount: 0,
    State: { Running: true, Status: 'running', Health: { Status: 'healthy' } },
    Config: { Hostname: 'abcdef123456', Image: 'fixture-image:1', Env: ['PRIVATE_KEY=' + secret, 'DOCKER_HOST=http://host.docker.internal:2375'],
      Cmd: ['service', '--config', '/etc/vector/vector.yaml'], Entrypoint: ['/entrypoint'], Labels: { 'com.supabase.cli.project': 'carcare-mobileapp' },
      Healthcheck: { Test: ['CMD-SHELL', 'wget --spider http://127.0.0.1:9001/health'], Interval: 10000000000, Timeout: 2000000000, Retries: 3 } },
    HostConfig: { AutoRemove: false, NetworkMode: 'supabase_network_carcare-mobileapp', RestartPolicy: { Name: 'unless-stopped' },
      Binds: ['/existing:/configuration:ro'], Mounts: [{ Type: 'volume', Source: 'preserved-volume', Target: '/data' }], Memory: 123456 },
    NetworkSettings: { Networks: { 'supabase_network_carcare-mobileapp': { Aliases: ['auth'], IPAMConfig: { IPv4Address: '172.20.0.7' }, DriverOpts: { retained: 'yes' }, IPAddress: '172.20.0.7' } } } };
}
test('plan is redacted and scoped; secrets/configuration never enter output', () => {
  for (const target of TARGETS) {
    const plan = makePlan(fixture(target), target);
    assert.equal(plan.changeRequired, true);
    assert.equal(JSON.stringify(plan).includes(secret), false);
    assert.equal(JSON.stringify(plan).includes('PRIVATE_KEY'), false);
  }
  const wrong = fixture(); wrong.Config.Labels['com.supabase.cli.project'] = 'other-project';
  assert.throws(() => makePlan(wrong, TARGETS[0]), /container_scope_mismatch/);
  assert.throws(() => makePlan(fixture(), { name: 'supabase_db_carcare-mobileapp', kind: 'auth' }), /container_scope_mismatch/);
});
test('Auth clone changes only required flag and auto hostname; mounts/network/image stay intact', () => {
  const original = fixture(), before = structuredClone(original), body = buildReplacement(original, TARGETS[0]);
  assert.ok(body.Env.includes('PRIVATE_KEY=' + secret));
  assert.ok(body.Env.includes(PASSWORD_FLAG + '=true'));
  assert.ok(body.Env.includes('GOTRUE_HOOK_PASSWORD_VERIFICATION_ATTEMPT_ENABLED=false'));
  assert.deepEqual(body.HostConfig, original.HostConfig);
  assert.deepEqual(body.Healthcheck, original.Config.Healthcheck);
  assert.deepEqual(body.NetworkingConfig.EndpointsConfig['supabase_network_carcare-mobileapp'], { Aliases: ['auth'], IPAMConfig: { IPv4Address: '172.20.0.7' }, DriverOpts: { retained: 'yes' } });
  assert.equal(body.Image, original.Image);
  assert.equal(body.Hostname, '');
  assert.deepEqual(original, before);
  original.Config.Hostname = 'custom-host';
  assert.equal(buildReplacement(original, TARGETS[0]).Hostname, 'custom-host');
});
test('Vector clone uses private read-only socket and a real HTTP readiness probe', () => {
  const original = fixture(TARGETS[1]), body = buildReplacement(original, TARGETS[1]);
  assert.ok(body.Env.includes('DOCKER_HOST=unix:///var/run/docker.sock'));
  assert.equal(body.Env.some((entry) => entry.includes('2375')), false);
  assert.ok(body.Env.includes('PRIVATE_KEY=' + secret));
  assert.deepEqual(body.HostConfig.Binds, original.HostConfig.Binds);
  assert.deepEqual(body.HostConfig.Mounts, [...original.HostConfig.Mounts, { Type: 'bind', Source: '/var/run/docker.sock', Target: '/var/run/docker.sock', ReadOnly: true }]);
  assert.deepEqual(body.Healthcheck.Test, VECTOR_PROBE);
  assert.equal(body.Healthcheck.Interval, original.Config.Healthcheck.Interval);
  assert.equal(body.Healthcheck.Retries, original.Config.Healthcheck.Retries);
  assert.equal(body.HostConfig.Memory, original.HostConfig.Memory);
});
test('already configured plans are idempotent', () => {
  for (const target of TARGETS) {
    const original = fixture(target), body = buildReplacement(original, target);
    original.Config = body; original.HostConfig = body.HostConfig;
    assert.equal(makePlan(original, target).changeRequired, false);
  }
});
function fakeEngine(original) {
  const calls = []; let replacement;
  return { calls,
    async inspect(id) { calls.push(['inspect', id]); return id === 'replacement' ? replacement : original; },
    async request(method, route, body) {
      calls.push([method, route, body]);
      if (method === 'GET' && route.includes('/archive')) return Buffer.from('in-memory config tar containing ' + secret);
      if (route.startsWith('/containers/create')) {
        replacement = { ...structuredClone(original), Id: 'replacement', Config: body, HostConfig: body.HostConfig };
        return { Id: 'replacement' };
      }
      return null;
    },
  };
}
test('successful replacement preserves original until health, then deletes backup without volumes', async () => {
  const original = fixture(), engine = fakeEngine(original);
  const result = await repairContainer(engine, TARGETS[0], original, {
    waitHealthy: async () => { assert.equal(engine.calls.some(([method]) => method === 'DELETE'), false); return original; },
  });
  assert.equal(result.result, 'configured');
  const operations = engine.calls.filter(([method]) => method !== 'inspect');
  assert.equal(operations[0][1], '/containers/abcdef1234567890/stop?t=10');
  assert.ok(operations[1][1].includes('/rename?name=supabase_auth_carcare-mobileapp__carcare_backup_'));
  assert.ok(operations[2][1].endsWith('/disconnect'));
  assert.ok(operations.at(-1)[1].endsWith('force=false&v=false'));
});
test('failed health restores original name, static network and prior running state', async () => {
  const original = fixture(), engine = fakeEngine(original), events = [];
  await assert.rejects(repairContainer(engine, TARGETS[0], original, {
    waitHealthy: async () => { throw new RuntimeFixError('replacement_health_timeout'); }, log: (event) => events.push(event),
  }), /replacement_health_timeout_rolled_back/);
  assert.ok(engine.calls.some(([method, route]) => method === 'DELETE' && route === '/containers/replacement?force=true&v=false'));
  assert.ok(engine.calls.some(([method, route]) => method === 'POST' && route === '/containers/abcdef1234567890/rename?name=supabase_auth_carcare-mobileapp'));
  const reconnect = engine.calls.find(([method, route]) => method === 'POST' && route.endsWith('/connect'));
  assert.equal(reconnect[2].EndpointConfig.IPAMConfig.IPv4Address, '172.20.0.7');
  assert.equal(engine.calls.at(-1)[1], '/containers/abcdef1234567890/start');
  assert.equal(JSON.stringify(events).includes(secret), false);
});
test('uncertain backup cleanup keeps the healthy replacement running', async () => {
  const original = fixture(), engine = fakeEngine(original), request = engine.request.bind(engine);
  engine.request = async (method, route, body) => {
    if (method === 'DELETE' && route.startsWith('/containers/' + original.Id + '?')) throw new RuntimeFixError('docker_request_timeout');
    return request(method, route, body);
  };
  const result = await repairContainer(engine, TARGETS[0], original, { waitHealthy: async () => original });
  assert.equal(result.result, 'configured');
  assert.equal(result.backupRemoved, false);
  assert.equal(engine.calls.some(([method, route]) => method === 'DELETE' && route.startsWith('/containers/replacement')), false);
});
test('Vector archives are transferred only in memory before health/socket verification', async () => {
  const original = fixture(TARGETS[1]), engine = fakeEngine(original); let probed = false;
  await repairContainer(engine, TARGETS[1], original, { waitHealthy: async () => original, probeVector: async () => { probed = true; } });
  const archive = engine.calls.find(([method]) => method === 'PUT');
  assert.ok(Buffer.isBuffer(archive[2]));
  assert.ok(archive[2].includes(Buffer.from(secret)));
  assert.equal(probed, true);
});
test('plan/default mode makes no Docker mutation calls', async () => {
  const calls = [], engine = { inspect: async (name) => fixture(TARGETS.find((target) => target.name === name)), request: async (...args) => calls.push(args) };
  const originalLog = console.log; const lines = []; console.log = (line) => lines.push(line);
  try { await main([], engine); } finally { console.log = originalLog; }
  assert.equal(calls.length, 0);
  assert.equal(lines.join('').includes(secret), false);
  assert.equal(JSON.parse(lines[0]).mode, 'plan');
});
