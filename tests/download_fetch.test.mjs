import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import http from 'node:http';

process.env.DFX_TEST_GUARD = '1';
const moduleData = fs.mkdtempSync(path.join(os.tmpdir(), 'rmm-download-module-test-'));
process.env.DFX_DATA_DIR = moduleData;
process.env.DFX_CACHE_DIR = path.join(moduleData, 'cache');
after(() => fs.rmSync(moduleData, { recursive: true, force: true }));
const { DownloadManager, allowedUrl, sanitizeFilename } = await import('../rmm-flix/downloads.mjs');
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
async function wait(predicate) {
  for (let n = 0; n < 400; n++) { if (predicate()) return; await sleep(15); }
  throw new Error('Timed out waiting for download state');
}
async function fixture(t, options = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'rmm-fetch-test-'));
  const state = { ranges: [], gets: 0, peak: 0, active: 0, ignoreRange: false, badRange: false, tag: '"one"', payload: Buffer.from(Array.from({ length: 256 * 1024 }, (_, i) => i % 251)) };
  const server = http.createServer((req, res) => {
    if (req.url === '/redirect') { res.writeHead(302, { Location: 'http://example.invalid/file.mp4' }); return res.end(); }
    if (req.url === '/nohead' && req.method === 'HEAD') { res.writeHead(405); return res.end(); }
    const offset = !state.ignoreRange && req.headers.range ? Number(req.headers.range.match(/bytes=(\d+)/)[1]) : 0;
    if (offset >= state.payload.length) { res.writeHead(416, { 'Content-Range': `bytes */${state.payload.length}` }); return res.end(); }
    const headers = { 'Content-Type': 'application/octet-stream', ETag: state.tag };
    if (req.url !== '/chunked') headers['Content-Length'] = state.payload.length - offset;
    if (offset) headers['Content-Range'] = `bytes ${state.badRange ? offset + 1 : offset}-${state.payload.length - 1}/${state.payload.length}`;
    res.writeHead(offset ? 206 : 200, headers);
    if (req.method === 'HEAD') return res.end();
    if (req.url === '/stall') { res.flushHeaders(); return; }
    state.gets++; state.active++; state.peak = Math.max(state.peak, state.active);
    if (req.headers.range) state.ranges.push(req.headers.range);
    let position = offset;
    const timer = setInterval(() => {
      if (position >= state.payload.length) { clearInterval(timer); return res.end(); }
      const end = Math.min(position + 8192, state.payload.length);
      res.write(state.payload.subarray(position, end)); position = end;
    }, 8);
    res.on('close', () => { clearInterval(timer); state.active--; });
  });
  for (;;) {
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    try { await fetch(`http://127.0.0.1:${server.address().port}/`, { method: 'HEAD' }); break; }
    catch (e) { server.closeAllConnections(); await new Promise(resolve => server.close(resolve)); if (e.cause?.message !== 'bad port') throw e; }
  }
  const manager = new DownloadManager(path.join(dir, 'state'), { fixture: true, ...options });
  const timer = setInterval(() => manager.tick(), 10);
  const url = `http://127.0.0.1:${server.address().port}`;
  t.after(async () => { clearInterval(timer); await manager.close(); server.closeAllConnections(); await new Promise(resolve => server.close(resolve)); fs.rmSync(dir, { recursive: true, force: true }); });
  return { dir, state, manager, url, timer };
}

test('strict HTTP host allow-list and complete Windows filename sanitation', () => {
  for (const url of ['https://172.16.50.7/a', 'http://172.16.50.0/a', 'http://172.16.50.256/a', 'http://172.16.51.7/a', 'http://user:pass@172.16.50.7/a', 'file:///C:/a']) assert.equal(allowedUrl(url), false, url);
  assert.equal(allowedUrl('http://127.0.0.1/a'), false);
  assert.equal(allowedUrl('http://172.16.50.14/a%20b.exe'), true);
  for (const name of ['CON', 'NUL.txt', 'COM1.mp4', 'LPT9.zip', 'CONIN$.exe', 'CON .txt']) assert.ok(sanitizeFilename(name).startsWith('_'));
  for (const name of ['..\\a/b<>:"|?*.mp4  ', 'a.' + 'x'.repeat(300), '🙂'.repeat(130) + '.jpeg']) {
    const safe = sanitizeFilename(name);
    assert.ok(safe.length <= 150); assert.equal(safe, safe.toWellFormed()); assert.doesNotMatch(safe, /[<>:"/\\|?*]|\.\.|[. ]$/);
  }
});
test('fetch start/pause/resume retains exact bytes and uses Range', async t => {
  const { manager, state, dir, url } = await fixture(t);
  const job = manager.enqueue({ url: url + '/movie', dir, name: 'বাংলা & É.mp4' });
  await wait(() => job.bytes > 16384);
  await manager.action({ action: 'pause', id: job.id });
  const bytes = fs.statSync(job.destination + '.part').size;
  assert.ok(bytes > 0); assert.equal(job.status, 'paused'); assert.equal(manager.running.size, 0);
  await manager.action({ action: 'resume', id: job.id });
  await wait(() => job.status === 'completed');
  assert.ok(state.ranges.includes(`bytes=${bytes}-`));
  assert.deepEqual(fs.readFileSync(job.destination), state.payload);
  assert.equal(fs.existsSync(job.destination + '.part'), false);
});
test('partial downloads survive worker restart and resume automatically', async t => {
  const { manager, state, dir, url, timer } = await fixture(t);
  const job = manager.enqueue({ url: url + '/movie', dir, name: 'Recovered.mp4' });
  await wait(() => job.bytes > 0);
  clearInterval(timer); await manager.close();
  const partial = fs.statSync(job.destination + '.part').size;
  const recovered = new DownloadManager(path.join(dir, 'state'), { fixture: true });
  const resumed = recovered.find(job.id);
  assert.equal(resumed.status, 'queued');
  const poll = setInterval(() => recovered.tick(), 10);
  try {
    await wait(() => resumed.status === 'completed');
    assert.ok(state.ranges.includes(`bytes=${partial}-`));
    assert.deepEqual(fs.readFileSync(resumed.destination), state.payload);
  } finally { clearInterval(poll); await recovered.close(); }
});
test('cancel closes transfer and removes its partial file', async t => {
  const { manager, dir, url } = await fixture(t);
  const job = manager.enqueue({ url: url + '/movie', dir });
  await wait(() => job.bytes > 0);
  await manager.action({ action: 'cancel', id: job.id });
  assert.equal(job.status, 'cancelled'); assert.equal(manager.running.size, 0);
  assert.equal(fs.existsSync(job.destination + '.part'), false); assert.equal(fs.existsSync(job.destination), false);
});
test('at most two transfers run; a third waits in the persistent queue', async t => {
  const { manager, state, dir, url } = await fixture(t);
  const jobs = Array.from({ length: 3 }, (_, i) => manager.enqueue({ url: url + '/' + i, dir, name: `film-${i}.mp4` }));
  await wait(() => manager.running.size === 2 && jobs[0].bytes > 0 && jobs[1].bytes > 0);
  assert.equal(jobs[2].status, 'queued');
  await wait(() => jobs.every(j => j.status === 'completed'));
  assert.equal(state.peak, 2);
});
test('disk-space failure is recorded before any file GET', async t => {
  const { manager, state, dir, url } = await fixture(t, { diskSpace: () => 0n });
  const job = manager.enqueue({ url: url + '/movie', dir });
  await wait(() => job.status === 'failed');
  assert.match(job.error, /free disk space/); assert.equal(state.gets, 0);
  assert.equal(fs.existsSync(job.destination), false);
});
test('stalled streams fail with a useful error and release their worker slot', async t => {
  const { manager, dir, url } = await fixture(t, { idleTimeout: 100 });
  const job = manager.enqueue({ url: url + '/stall', dir });
  await wait(() => job.status === 'failed' && manager.running.size === 0);
  assert.match(job.error, /stalled/);
});
test('server ignoring Range restarts, never appends duplicate data', async t => {
  const { manager, state, dir, url } = await fixture(t);
  const job = manager.enqueue({ url: url + '/movie', dir });
  await wait(() => job.bytes > 0); await manager.action({ action: 'pause', id: job.id });
  state.ignoreRange = true; await manager.action({ action: 'resume', id: job.id });
  await wait(() => job.status === 'completed');
  assert.deepEqual(fs.readFileSync(job.destination), state.payload);
});
test('invalid Content-Range fails without publishing a corrupt file', async t => {
  const { manager, state, dir, url } = await fixture(t);
  const job = manager.enqueue({ url: url + '/movie', dir });
  await wait(() => job.bytes > 0); await manager.action({ action: 'pause', id: job.id });
  state.badRange = true; await manager.action({ action: 'resume', id: job.id });
  await wait(() => job.status === 'failed');
  assert.match(job.error, /Content-Range/); assert.equal(fs.existsSync(job.destination), false);
});
test('source validator change discards stale partial bytes', async t => {
  const { manager, state, dir, url } = await fixture(t);
  const job = manager.enqueue({ url: url + '/movie', dir });
  await wait(() => job.bytes > 0); await manager.action({ action: 'pause', id: job.id });
  state.tag = '"two"'; state.payload = Buffer.alloc(state.payload.length, 0x41);
  await manager.action({ action: 'resume', id: job.id }); await wait(() => job.status === 'completed');
  assert.deepEqual(fs.readFileSync(job.destination), state.payload);
});
test('redirects outside gateway are refused and existing destinations are never replaced', async t => {
  const { manager, dir, url } = await fixture(t);
  const refused = manager.enqueue({ url: url + '/redirect', dir });
  await wait(() => refused.status === 'failed'); assert.match(refused.error, /outside the allowed/);
  const job = manager.enqueue({ url: url + '/movie', dir });
  await wait(() => job.bytes > 0);
  fs.writeFileSync(job.destination, 'keep existing file');
  await wait(() => job.status === 'failed');
  assert.equal(fs.readFileSync(job.destination, 'utf8'), 'keep existing file');
});
test('HEAD-unsupported and unknown-length streams complete; open uses recorded path', async t => {
  const opened = [];
  const { manager, state, dir, url } = await fixture(t, { openFolder: async dest => opened.push(dest) });
  for (const endpoint of ['/nohead', '/chunked']) {
    const job = manager.enqueue({ url: url + endpoint, dir });
    await wait(() => job.status === 'completed');
    assert.deepEqual(fs.readFileSync(job.destination), state.payload);
    assert.equal(job.size, state.payload.length);
    await manager.action({ action: 'open', id: job.id });
    assert.equal(opened.at(-1), job.destination);
  }
});
