// Explicit/manual check, never part of the offline test suite. Downloads at most 2 MiB.
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';
import assert from 'node:assert/strict';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const state = path.join(root, 'packaging/out/step5-live');
fs.mkdirSync(path.join(state, 'data'), { recursive: true });
fs.writeFileSync(path.join(state, 'data/config.json'), '{"tmdbEnabled":false}');
const url = process.argv[2] || 'http://172.16.50.7/DHAKA-FLIX-7/English%20Movies/%282026%29/18th%20Rose%20%282026%29%20720p%20NF%20%5BDual%20Audio%5D/a_AL_.jpg';
const port = 47350 + Math.floor(Math.random() * 100);
const worker = spawn(process.execPath, [path.join(root, 'rmm-flix/tmdb_worker.mjs')], {
  env: { ...process.env, DFX_PORT: String(port), DFX_TEST_GUARD: '1', RMM_FIXTURE_GATEWAY_URL: '',
    DFX_DATA_DIR: path.join(state, 'data'), DFX_CACHE_DIR: path.join(state, 'cache'), DFX_TMDB_API_KEY: '', DFX_TMDB_READ_TOKEN: '' },
  stdio: 'ignore', windowsHide: true,
});
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const call = async (endpoint, body) => (await fetch(`http://127.0.0.1:${port}/download/${endpoint}`,
  body === undefined ? {} : { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })).json();
try {
  let ready = false;
  for (let n = 0; n < 60; n++) { try { ready = !!(await call('list')).jobs; } catch {} if (ready) break; await sleep(100); }
  assert.ok(ready, 'worker readiness');
  const info = await call('probe', { url });
  assert.ok(info.length > 0 && info.length <= 2 * 1024 * 1024, JSON.stringify(info));
  const started = await call('start', { url, name: 'RMM-Flix-Step5-gateway-sample.jpg' });
  assert.ok(started.job, JSON.stringify(started));
  let job;
  for (let n = 0; n < 150; n++) {
    job = (await call('list')).jobs.find(j => j.id === started.job.id);
    if (job.status === 'completed' || job.status === 'failed') break;
    await sleep(100);
  }
  assert.equal(job.status, 'completed', job.error);
  const actual = fs.statSync(job.destination).size;
  assert.equal(actual, info.length);
  const proof = { url, destination: job.destination, serverBytes: info.length, actualBytes: actual, status: job.status };
  fs.writeFileSync(path.join(state, 'proof.json'), JSON.stringify(proof, null, 2));
  console.log(JSON.stringify(proof, null, 2));
} finally { worker.kill(); await once(worker, 'exit'); }
