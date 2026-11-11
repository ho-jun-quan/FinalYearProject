#!/usr/bin/env node
'use strict';
// Start the local stack, then reapply CLI-unmanaged runtime prerequisites.
const fs = require('node:fs');
const path = require('node:path');
const {spawn} = require('node:child_process');
const root = path.resolve(__dirname, '..');

async function main() {
  if (process.argv.length !== 2) throw new Error('Usage: npm run supabase:start');
  const shim = path.join(root, 'node_modules/supabase/dist/supabase.js');
  if (!fs.existsSync(shim)) throw new Error('Install the repository CLI with npm ci first.');
  console.log('Starting local Supabase. CLI credential output is suppressed.');
  await new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [shim, 'start', '--workdir', root], {
      cwd: root, shell: false, stdio: ['inherit', 'ignore', 'pipe'],
    });
    let pending = '';
    child.stderr.setEncoding('utf8');
    child.stderr.on('data', (chunk) => {
      pending += chunk;
      const lines = pending.split('\n'); pending = lines.pop();
      for (const line of lines) process.stderr.write(line
        .replace(/sb(?:p|_secret|_publishable)_[A-Za-z0-9_-]+/g, '[redacted]')
        .replace(/eyJ[A-Za-z0-9_.-]+/g, '[redacted]') + '\n');
    });
    child.on('error', () => reject(new Error('Could not start the installed Supabase CLI.')));
    child.on('close', (code) => code === 0 ? resolve() : reject(new Error('Supabase startup failed. Inspect local container health before retrying.')));
  });
  await require('./configure_local_supabase.cjs').main(['--apply']);
  console.log('Local Supabase prerequisites ready. Studio: http://127.0.0.1:54323');
}
if (require.main === module) main().catch((error) => { console.error(error.message); process.exitCode = 1; });
module.exports = {main};
