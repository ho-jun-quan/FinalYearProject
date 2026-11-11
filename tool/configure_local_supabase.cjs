#!/usr/bin/env node
'use strict';
// Plan by default: node tool/configure_local_supabase.cjs
// Apply only after reviewing the plan: node tool/configure_local_supabase.cjs --apply
// Local Docker only. No environment values/config archives are written to disk.
// Re-run after Supabase CLI recreates these managed containers: this repairs
// runtime configuration and does not change CLI templates or hosted projects.
// A read-only socket bind does not restrict Docker API permissions; Vector is
// already a trusted stack component. Never expose an unauthenticated TCP daemon.
const http = require('node:http');
const PROJECT = 'carcare-mobileapp';
const TARGETS = [
  { kind: 'auth', name: `supabase_auth_${PROJECT}` },
  { kind: 'vector', name: `supabase_vector_${PROJECT}` },
];
const PASSWORD_FLAG = 'GOTRUE_SECURITY_UPDATE_PASSWORD_REQUIRE_CURRENT_PASSWORD';
const NATIVE_HOOK_FLAG = 'GOTRUE_HOOK_PASSWORD_VERIFICATION_ATTEMPT_ENABLED';
const SOCKET = '/var/run/docker.sock';
const VECTOR_PROBE = ['CMD-SHELL', 'wget -q -T 2 -O /dev/null http://127.0.0.1:9001/health'];
const clone = (value) => structuredClone(value);

class RuntimeFixError extends Error {
  constructor(code, status) { super(code); this.code = code; this.status = status; }
}

class DockerEngine {
  constructor(socketPath = process.platform === 'win32' ? '//./pipe/docker_engine' : SOCKET) {
    this.socketPath = socketPath;
  }
  request(method, route, body, { raw = false, contentType = 'application/json' } = {}) {
    return new Promise((resolve, reject) => {
      const bytes = body === undefined ? null : Buffer.isBuffer(body) ? body : Buffer.from(JSON.stringify(body));
      const request = http.request({ socketPath: this.socketPath, path: route, method,
        headers: bytes ? { 'content-type': contentType, 'content-length': bytes.length } : {} }, (response) => {
        const chunks = []; let size = 0;
        response.on('data', (chunk) => {
          size += chunk.length;
          if (size > 8 * 1024 * 1024) request.destroy(new RuntimeFixError('docker_response_too_large'));
          else chunks.push(chunk);
        });
        response.on('error', reject);
        response.on('end', () => {
          if (response.statusCode >= 400) return reject(new RuntimeFixError('docker_request_failed', response.statusCode));
          const buffer = Buffer.concat(chunks);
          if (raw) return resolve(buffer);
          if (buffer.length === 0) return resolve(null);
          try { resolve(JSON.parse(buffer.toString('utf8'))); }
          catch { reject(new RuntimeFixError('docker_response_invalid')); }
        });
      });
      request.setTimeout(30000, () => request.destroy(new RuntimeFixError('docker_request_timeout')));
      request.on('error', (error) => reject(error instanceof RuntimeFixError ? error : new RuntimeFixError('docker_unavailable')));
      request.end(bytes);
    });
  }
  inspect(id) { return this.request('GET', `/containers/${encodeURIComponent(id)}/json`); }
}

function environment(container) {
  return Object.fromEntries((container.Config.Env || []).map((entry) => {
    const separator = entry.indexOf('=');
    return [entry.slice(0, separator), entry.slice(separator + 1)];
  }));
}

function setEnvironment(values, name, value) {
  return [...(values || []).filter((entry) => !entry.startsWith(name + '=')), name + '=' + value];
}

function assertTarget(container, target) {
  if (!TARGETS.some((known) => known.name === target.name && known.kind === target.kind) ||
      container.Name !== '/' + target.name || container.Config.Labels?.['com.supabase.cli.project'] !== PROJECT) {
    throw new RuntimeFixError('container_scope_mismatch');
  }
  if (!container.Config.Healthcheck?.Test || container.Config.Healthcheck.Test[0] === 'NONE') {
    throw new RuntimeFixError('container_healthcheck_missing');
  }
  if (container.HostConfig.AutoRemove || !Object.keys(container.NetworkSettings.Networks || {}).length) {
    throw new RuntimeFixError('unsupported_container_configuration');
  }
}

function endpoints(container) {
  const result = {};
  for (const [name, network] of Object.entries(container.NetworkSettings.Networks || {})) {
    const config = {};
    for (const field of ['IPAMConfig', 'Links', 'Aliases', 'MacAddress', 'DriverOpts']) {
      if (network[field] !== undefined && network[field] !== null && network[field] !== '') config[field] = clone(network[field]);
    }
    result[name] = config;
  }
  return result;
}

function socketMounted(container) {
  return (container.HostConfig.Mounts || []).some((mount) => mount.Target === SOCKET && mount.Source === SOCKET && mount.ReadOnly === true) ||
    (container.HostConfig.Binds || []).includes(`${SOCKET}:${SOCKET}:ro`);
}

function buildReplacement(container, target) {
  assertTarget(container, target);
  const config = clone(container.Config), host = clone(container.HostConfig);
  // Docker-generated hostnames identify the OLD container. Let Docker generate
  // a new one, particularly so Vector can exclude its own logs correctly.
  if (config.Hostname === container.Id.slice(0, 12)) config.Hostname = '';
  config.Image = container.Image; // Reuse the exact local image; never pull.
  if (target.kind === 'auth') {
    config.Env = setEnvironment(setEnvironment(config.Env, PASSWORD_FLAG, 'true'), NATIVE_HOOK_FLAG, 'false');
  }
  else {
    config.Env = setEnvironment(config.Env, 'DOCKER_HOST', 'unix://' + SOCKET);
    host.Binds = (host.Binds || []).filter((bind) => !/:\/var\/run\/docker\.sock(?::[^:]*)?$/.test(bind));
    host.Mounts = (host.Mounts || []).filter((mount) => mount.Target !== SOCKET);
    host.Mounts.push({ Type: 'bind', Source: SOCKET, Target: SOCKET, ReadOnly: true });
    // Vector 0.58 still exposes HTTP GET /health on its API port. Portable
    // BusyBox flags avoid legacy wget HEAD/spider option incompatibility.
    config.Healthcheck = { ...config.Healthcheck, Test: [...VECTOR_PROBE] };
  }
  return { ...config, HostConfig: host, NetworkingConfig: { EndpointsConfig: endpoints(container) } };
}

function safeState(container) {
  return { status: container.State?.Status, health: container.State?.Health?.Status ?? null,
    restartCount: container.RestartCount ?? 0 };
}

function makePlan(container, target) {
  assertTarget(container, target);
  const env = environment(container);
  const changed = target.kind === 'auth' ? env[PASSWORD_FLAG] !== 'true' || env[NATIVE_HOOK_FLAG] !== 'false' :
    env.DOCKER_HOST !== 'unix://' + SOCKET || !socketMounted(container) ||
    JSON.stringify(container.Config.Healthcheck.Test) !== JSON.stringify(VECTOR_PROBE);
  return { container: target.name, kind: target.kind, image: container.Config.Image,
    state: safeState(container), changeRequired: changed,
    changes: target.kind === 'auth' ? { requireCurrentPassword: true, nativePasswordHook: false, lockout: 'CarCare API' } : {
      dockerTransport: 'private Unix socket', socketBind: { source: SOCKET, target: SOCKET, readOnly: true },
      healthProbe: 'GET http://127.0.0.1:9001/health (HTTP success required)',
      preserveConfiguration: '/etc/vector copied through memory',
    }, networks: Object.keys(container.NetworkSettings.Networks || {}),
    rollback: 'Keep stopped original until replacement is healthy; restore it on failure' };
}

async function waitHealthy(engine, id, { timeoutMs = 90000, intervalMs = 2000, stableMs = 4000 } = {}) {
  const deadline = Date.now() + timeoutMs; let healthySince;
  while (Date.now() < deadline) {
    const container = await engine.inspect(id);
    if (container.State?.Status === 'exited' || container.State?.Status === 'dead' || container.RestartCount > 3) {
      throw new RuntimeFixError('replacement_not_running');
    }
    if (container.State?.Running && container.State.Health?.Status === 'healthy') {
      healthySince ??= Date.now();
      if (Date.now() - healthySince >= stableMs) return container;
    } else healthySince = undefined;
    await new Promise((resolve) => setTimeout(resolve, intervalMs));
  }
  throw new RuntimeFixError('replacement_health_timeout');
}

async function probeVector(engine, id) {
  const execution = await engine.request('POST', `/containers/${id}/exec`, {
    AttachStdout: true, AttachStderr: true, Tty: false,
    Cmd: ['sh', '-c', `test -S ${SOCKET} && ${VECTOR_PROBE[1]}`],
  });
  await engine.request('POST', `/exec/${execution.Id}/start`, { Detach: false, Tty: false }, { raw: true });
  const status = await engine.request('GET', `/exec/${execution.Id}/json`);
  if (status.Running || status.ExitCode !== 0) throw new RuntimeFixError('vector_socket_or_http_probe_failed');
}

async function repairContainer(engine, target, original, options = {}) {
  const log = options.log ?? (() => {}), healthy = options.waitHealthy ?? waitHealthy;
  const plan = makePlan(original, target);
  if (!plan.changeRequired) return { container: target.name, result: 'already_configured', state: safeState(original) };
  const current = await engine.inspect(target.name);
  if (current.Id !== original.Id) throw new RuntimeFixError('container_changed_during_plan');
  // Supabase CLI writes Vector configuration into the writable layer. A config
  // clone alone loses it, so copy only this directory via in-memory tar bytes.
  const archive = target.kind === 'vector' ? await engine.request('GET', `/containers/${original.Id}/archive?path=%2Fetc%2Fvector`, undefined, { raw: true }) : null;
  const definition = buildReplacement(original, target), networkConfigs = endpoints(original);
  const backupName = `${target.name}__carcare_backup_${Date.now()}`;
  const wasRunning = !!original.State.Running || original.State.Status === 'restarting';
  const detached = []; let renamed = false, replacement;
  try {
    if (wasRunning) await engine.request('POST', `/containers/${original.Id}/stop?t=10`);
    await engine.request('POST', `/containers/${original.Id}/rename?name=${encodeURIComponent(backupName)}`);
    renamed = true;
    for (const name of Object.keys(networkConfigs)) {
      await engine.request('POST', `/networks/${encodeURIComponent(name)}/disconnect`, { Container: original.Id, Force: false });
      detached.push(name);
    }
    log({ container: target.name, stage: 'original_stopped_and_preserved' });
    replacement = await engine.request('POST', `/containers/create?name=${encodeURIComponent(target.name)}`, definition);
    if (!replacement?.Id) throw new RuntimeFixError('replacement_creation_failed');
    if (archive) await engine.request('PUT', `/containers/${replacement.Id}/archive?path=%2Fetc`, archive, { contentType: 'application/x-tar' });
    await engine.request('POST', `/containers/${replacement.Id}/start`);
    log({ container: target.name, stage: 'waiting_for_health' });
    let ready = await healthy(engine, replacement.Id);
    if (target.kind === 'vector') await (options.probeVector ?? probeVector)(engine, replacement.Id);
    // Validate only whitelisted settings. Full environment stays in memory.
    ready = await engine.inspect(replacement.Id);
    if (environment(ready)[target.kind === 'auth' ? PASSWORD_FLAG : 'DOCKER_HOST'] !== (target.kind === 'auth' ? 'true' : 'unix://' + SOCKET)) {
      throw new RuntimeFixError('replacement_setting_not_applied');
    }
    if (target.kind === 'auth' && environment(ready)[NATIVE_HOOK_FLAG] !== 'false') throw new RuntimeFixError('native_hook_not_disabled');
    if (target.kind === 'vector' && !socketMounted(ready)) throw new RuntimeFixError('vector_socket_mount_not_applied');
    // Health is the commit point. Cleanup failure must never destroy the healthy
    // replacement, especially when a DELETE acknowledgement was lost.
    let backupRemoved = true;
    try { await engine.request('DELETE', `/containers/${original.Id}?force=false&v=false`); }
    catch { backupRemoved = false; log({ container: target.name, stage: 'healthy_backup_cleanup_pending', backup: backupName }); }
    return { container: target.name, result: 'configured', state: safeState(ready),
      verified: target.kind === 'auth' ? { requireCurrentPassword: true, nativePasswordHook: false } : { dockerHost: 'unix://' + SOCKET, readOnlySocket: true, socketAndHttpHealthProbe: true }, backupRemoved,
      ...(backupRemoved ? {} : { backup: backupName }) };
  } catch (error) {
    log({ container: target.name, stage: 'rolling_back', reason: error instanceof RuntimeFixError ? error.code : 'docker_operation_failed' });
    try {
      if (replacement?.Id) await engine.request('DELETE', `/containers/${replacement.Id}?force=true&v=false`);
      if (renamed) await engine.request('POST', `/containers/${original.Id}/rename?name=${encodeURIComponent(target.name)}`);
      for (const name of detached) await engine.request('POST', `/networks/${encodeURIComponent(name)}/connect`, { Container: original.Id, EndpointConfig: networkConfigs[name] });
      if (wasRunning) await engine.request('POST', `/containers/${original.Id}/start`);
    } catch { throw new RuntimeFixError('rollback_requires_manual_attention'); }
    throw new RuntimeFixError(error instanceof RuntimeFixError ? error.code + '_rolled_back' : 'runtime_fix_failed_rolled_back', error.status);
  }
}

async function main(args = process.argv.slice(2), engine = new DockerEngine()) {
  if (args.includes('--help')) { console.log('Usage: node tool/configure_local_supabase.cjs [--plan | --apply]'); return; }
  if (args.some((arg) => !['--plan', '--apply'].includes(arg)) || (args.includes('--plan') && args.includes('--apply'))) throw new RuntimeFixError('invalid_arguments');
  const inspected = [];
  for (const target of TARGETS) inspected.push({ target, container: await engine.inspect(target.name) });
  const plans = inspected.map(({ target, container }) => makePlan(container, target));
  console.log(JSON.stringify({ mode: args.includes('--apply') ? 'apply' : 'plan', project: PROJECT, plans }, null, 2));
  if (!args.includes('--apply')) return;
  for (const { target, container } of inspected) {
    const result = await repairContainer(engine, target, container, { log: (event) => console.log(JSON.stringify(event)) });
    console.log(JSON.stringify(result));
  }
}

module.exports = { DockerEngine, RuntimeFixError, TARGETS, PASSWORD_FLAG, VECTOR_PROBE,
  environment, makePlan, buildReplacement, repairContainer, main };
if (require.main === module) main().catch((error) => {
  console.error(JSON.stringify({ error: { code: error instanceof RuntimeFixError ? error.code : 'runtime_fix_failed',
    ...(error instanceof RuntimeFixError && error.status ? { dockerStatus: error.status } : {}),
    message: 'Local runtime repair did not complete. No secret values were printed; inspect scoped container health before retrying.' } }));
  process.exitCode = 1;
});
