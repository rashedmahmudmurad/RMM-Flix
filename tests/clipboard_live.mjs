// Opt-in Windows clipboard round-trip; --serve keeps a local paste page open for browser verification.
import fs from 'node:fs';
import path from 'node:path';
import http from 'node:http';
import { spawn, execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';
import assert from 'node:assert/strict';
const execute = promisify(execFile), root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const dir = fs.mkdtempSync(path.join(root, 'packaging/out/step6-clipboard-'));
const title = "A & B's বাংলা É Movie.mp4";
const filePath = '/media/' + encodeURIComponent(title).replace(/'/g, '%27');
const htmlTitle = title.replaceAll('&', '&amp;').replaceAll('<', '&lt;');
const server = http.createServer((req, res) => {
  res.setHeader('Content-Type', 'text/html; charset=utf-8');
  if (req.url === '/paste') return res.end(`<!doctype html><title>RMM clipboard test</title><h1>Paste the copied file link</h1><textarea id="paste" aria-label="Copied file link" rows="5" cols="100"></textarea><p><a id="open" href="#">Open copied link</a></p><script>document.querySelector('#paste').addEventListener('input',e=>{document.querySelector('#open').href=e.target.value.trim()})</script>`);
  if (req.url === filePath) return res.end(`<h1>Clipboard link opened</h1><p>${htmlTitle}</p>`);
  if (req.url === '/media/') return res.end(`<a href="${filePath}">${htmlTitle}</a>`);
  res.end('<a href="/media/">Movies</a>');
});
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
const origin = `http://127.0.0.1:${server.address().port}`, url = origin + filePath;
const port = 47450 + Math.floor(Math.random() * 100);
fs.mkdirSync(path.join(dir, 'data')); fs.writeFileSync(path.join(dir, 'data/config.json'), '{"tmdbEnabled":false}');
const worker = spawn(process.execPath, [path.join(root, 'rmm-flix/tmdb_worker.mjs')], {
  env: { ...process.env, DFX_PORT: String(port), DFX_TEST_GUARD: '1', RMM_FIXTURE_GATEWAY_URL: origin + '/',
    DFX_DATA_DIR: path.join(dir, 'data'), DFX_CACHE_DIR: path.join(dir, 'cache'), DFX_TMDB_API_KEY: '', DFX_TMDB_READ_TOKEN: '' },
  stdio: 'ignore', windowsHide: true,
});
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
try {
  let ready = false;
  for (let n = 0; n < 60; n++) { try { ready = (await fetch(`http://127.0.0.1:${port}/health`)).ok; } catch {} if (ready) break; await sleep(100); }
  assert.ok(ready, 'worker readiness');
  const response = await fetch(`http://127.0.0.1:${port}/clipboard`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ text: url }) });
  const copied = await response.json();
  assert.equal(copied.ok, true, copied.error);
  const { stdout } = await execute('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command',
    '[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); [Console]::Write((Get-Clipboard -Raw))'], { windowsHide: true, encoding: 'utf8' });
  assert.equal(stdout, copied.text);
  assert.equal(copied.text, url);
  assert.match(await (await fetch(stdout)).text(), /Clipboard link opened/);
  const proof = { clipboardRoundTrip: 'PASS', specialTitle: title, url, pastePage: origin + '/paste', stateDir: dir };
  fs.writeFileSync(path.join(root, 'packaging/out/clipboard-ready.json'), JSON.stringify(proof, null, 2));
  console.log(JSON.stringify(proof, null, 2));
  if (process.argv.includes('--serve')) {
    console.log('Waiting for browser paste verification; create the stop file in stateDir to finish.');
    for (let n = 0; n < 600 && !fs.existsSync(path.join(dir, 'stop')); n++) await sleep(1000);
  }
} finally {
  worker.kill(); await once(worker, 'exit'); server.closeAllConnections(); await new Promise(resolve => server.close(resolve));
}
