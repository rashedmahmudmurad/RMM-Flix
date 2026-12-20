import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import http from 'node:http';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';

const workerPath = fileURLToPath(new URL('../rmm-flix/tmdb_worker.mjs', import.meta.url));
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
test('guarded HTTP download API: start/list/pause/resume/cancel and process restart', async t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'rmm-download-api-test-'));
  const payload = Buffer.alloc(512 * 1024, 0x64), ranges = [];
  const gateway = http.createServer((req, res) => {
    if (req.url === '/' || req.url === '/index.html') return res.end('<a href="/files/">Movies</a>');
    if (req.url === '/files/') return res.end('<a href="test.mp4">test.mp4</a><a href="test.srt">test.srt</a>');
    const offset = Number(req.headers.range?.match(/bytes=(\d+)/)?.[1] || 0);
    if (req.headers.range) ranges.push(offset);
    const headers = { 'Content-Length': payload.length - offset, ETag: '"fixture"' };
    if (offset) headers['Content-Range'] = `bytes ${offset}-${payload.length - 1}/${payload.length}`;
    res.writeHead(offset ? 206 : 200, headers);
    if (req.method === 'HEAD') return res.end();
    let position = offset;
    const timer = setInterval(() => {
      if (position >= payload.length) { clearInterval(timer); return res.end(); }
      const end = Math.min(payload.length, position + 8192); res.write(payload.subarray(position, end)); position = end;
    }, 10);
    res.on('close', () => clearInterval(timer));
  });
  for (;;) {
    await new Promise(resolve => gateway.listen(0, '127.0.0.1', resolve));
    try { await fetch(`http://127.0.0.1:${gateway.address().port}/`); break; }
    catch (e) { gateway.closeAllConnections(); await new Promise(resolve => gateway.close(resolve)); if (e.cause?.message !== 'bad port') throw e; }
  }
  const reservation = http.createServer();
  await new Promise(resolve => reservation.listen(0, '127.0.0.1', resolve));
  const port = reservation.address().port;
  await new Promise(resolve => reservation.close(resolve));
  const origin = `http://127.0.0.1:${gateway.address().port}`;
  fs.mkdirSync(path.join(dir, 'data'));
  fs.writeFileSync(path.join(dir, 'data/config.json'), '{"tmdbEnabled":false}');
  const env = { ...process.env, DFX_TEST_GUARD: '1', DFX_PORT: String(port), DFX_DATA_DIR: path.join(dir, 'data'),
    DFX_CACHE_DIR: path.join(dir, 'cache'), RMM_FIXTURE_GATEWAY_URL: origin + '/', DFX_TMDB_API_KEY: '', DFX_TMDB_READ_TOKEN: '' };
  let child;
  async function startWorker() {
    child = spawn(process.execPath, [workerPath], { env, stdio: 'ignore', windowsHide: true });
    for (let n = 0; n < 80; n++) {
      try { if ((await fetch(`http://127.0.0.1:${port}/health`)).ok) return; } catch {}
      await sleep(50);
    }
    throw new Error('Worker did not start');
  }
  const call = async (endpoint, body) => {
    const response = await fetch(`http://127.0.0.1:${port}/download/${endpoint}`, body === undefined ? {} :
      { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
    return response.json();
  };
  async function until(id, predicate) {
    for (let n = 0; n < 300; n++) {
      const job = (await call('list')).jobs.find(j => j.id === id);
      if (predicate(job)) return job;
      await sleep(20);
    }
    throw new Error('Download API timed out');
  }
  t.after(async () => {
    if (child?.exitCode === null) { child.kill(); await once(child, 'exit'); }
    gateway.closeAllConnections(); await new Promise(resolve => gateway.close(resolve));
    fs.rmSync(dir, { recursive: true, force: true });
  });
  await startWorker();
  for (const endpoint of ['start', 'pause', 'resume', 'cancel', 'open']) {
    const rejected = await fetch(`http://127.0.0.1:${port}/download/${endpoint}`, {
      method: 'POST', headers: { Origin: 'http://example.invalid', 'Content-Type': 'application/json' }, body: '{}',
    }); assert.equal(rejected.status, 403, endpoint);
  }
  assert.equal((await fetch(`http://127.0.0.1:${port}/download/start`, { method: 'POST', body: '{}' })).status, 403);
  const invalid = await call('start', { url: 'http://example.invalid/movie.mp4', dir });
  assert.match(invalid.error, /outside the allowed/);
  const files = await call('files', { url: origin + '/files/' });
  assert.deepEqual(files.files.map(f => f.title), ['test.mp4', 'test.srt']);
  const probe = await call('probe', { url: origin + '/files/test.mp4' });
  assert.equal(probe.length, payload.length);
  const { job: one } = await call('start', { url: origin + '/files/test.mp4', name: 'A & বাংলা.mp4', dir: path.join(dir, 'downloads') });
  await until(one.id, j => j.bytes > 0);
  assert.equal((await call('pause', { id: one.id })).job.status, 'paused');
  const partial = fs.statSync(one.destination + '.part').size;
  await call('resume', { id: one.id });
  const complete = await until(one.id, j => j.status === 'completed');
  assert.equal(complete.bytes, payload.length); assert.deepEqual(fs.readFileSync(one.destination), payload); assert.ok(ranges.includes(partial));
  const { job: two } = await call('start', { url: origin + '/files/test.mp4', name: 'A & বাংলা.mp4', dir: path.join(dir, 'downloads') });
  assert.match(two.name, / \(2\)\.mp4$/);
  await until(two.id, j => j.bytes > 0);
  await call('cancel', { id: two.id });
  assert.equal(fs.existsSync(two.destination + '.part'), false);
  const { job: three } = await call('start', { url: origin + '/files/test.mp4', dir });
  await until(three.id, j => j.bytes > 0);
  child.kill(); await once(child, 'exit');
  const recoveredBytes = fs.statSync(three.destination + '.part').size;
  await startWorker();
  await until(three.id, j => j.status === 'completed');
  assert.ok(ranges.includes(recoveredBytes)); assert.deepEqual(fs.readFileSync(three.destination), payload);
  const missing = await call('open', { id: 'missing' }); assert.match(missing.error, /not found/);
});
