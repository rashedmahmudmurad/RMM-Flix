// Windows mpv smoke test, using the shipped configuration/scripts and real worker API.
// Run: <node> tests/browse_player.mjs [path-to-mpv.com]
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import http from 'node:http';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import assert from 'node:assert/strict';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const app = path.join(root, 'packaging/out/work/RMMFlix/app');
const mpv = process.argv[2] || path.join(root, 'packaging/out/bootstrap-check/mpv-20261210-afd386480c/mpv.com');
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'rmm-browse-player-'));
const anchor = (href, name) => `<a href="${href}">${name}</a>`;
const gateway = http.createServer((req, res) => {
  res.setHeader('Content-Type', 'text/html');
  const pages = {
    '/index.html': anchor('/English%20Movies/', 'Movies') + anchor('/Software/', 'Software'),
    '/': anchor('/English%20Movies/', 'English Movies') + anchor('/Software/', 'Software'),
    '/English%20Movies/': anchor('(2026)/', '(2026)'),
    '/English%20Movies/(2026)/': anchor('Example/', 'Example'),
    '/English%20Movies/(2026)/Example/': anchor('unexpected-picture.jpg', 'unexpected-picture.jpg') + anchor('Example.mp4', 'Example.mp4'),
    '/Software/': anchor('Setup.exe', 'Setup.exe'),
  };
  res.end(pages[req.url] || '');
});
await new Promise(resolve => gateway.listen(0, '127.0.0.1', resolve));
const free = http.createServer();
await new Promise(resolve => free.listen(0, '127.0.0.1', resolve));
const port = free.address().port;
await new Promise(resolve => free.close(resolve));
const env = { ...process.env, DFX_TEST_GUARD: '1', DFX_DATA_DIR: path.join(temp, 'data'),
  DFX_CACHE_DIR: path.join(temp, 'cache'), DFX_HOME_DIR: path.join(temp, 'home'),
  DFX_PORT: String(port), DFX_NODE: process.execPath, DFX_TMDB_API_KEY: '', DFX_TMDB_READ_TOKEN: '',
  RMM_FIXTURE_GATEWAY_URL: `http://127.0.0.1:${gateway.address().port}/` };
for (const dir of [env.DFX_DATA_DIR, env.DFX_CACHE_DIR, env.DFX_HOME_DIR]) fs.mkdirSync(dir, { recursive: true });
fs.writeFileSync(path.join(env.DFX_DATA_DIR, 'config.json'), JSON.stringify({ tmdbEnabled: false }));
const probe = path.join(temp, 'probe.lua');
fs.writeFileSync(probe, `
local function at(t, fn) mp.add_timeout(t, fn) end
local function click(x,y) mp.commandv('mouse', tostring(x), tostring(y), '0') end
local function check(name, fn)
  local state = mp.get_property_native('user-data/rmm/browser') or {}
  local ok, result = pcall(fn, state)
  mp.msg.info((ok and result and 'PASS ' or 'FAIL ') .. name)
end
at(0.5, function() click(405,23) end)
at(1.1, function() check('browse-loaded', function(s) return s.count == 2 and not s.loading and s.error == '' end) end)
at(1.2, function() click(100,120) end)
at(1.8, function() check('movies-category', function(s) return s.group == 'Movies' and s.count == 1 end) click(60,280) end)
at(2.4, function() check('english-folder', function(s) return s.url:find('English%%20Movies/$') and s.count == 1 end) click(60,280) end)
at(3.0, function() check('year-folder', function(s) return s.url:find('/%(2026%)/$') and s.count == 1 end) click(140,337) end)
at(3.5, function() mp.commandv('keypress','ESC') end)
at(3.9, function() check('detail-back-to-folder', function(s) return s.url:find('/%(2026%)/$') and not s.loading end) click(245,177) end)
at(4.5, function() check('year-sort', function(s) return s.sort == 'year' end) click(400,177) mp.commandv('keypress','E') end)
at(5.2, function() check('folder-filter', function(s) return s.filtering and s.total == 1 end) mp.commandv('keypress','ESC') end)
at(5.6, function() mp.commandv('keypress','ESC') end)
at(6.1, function() check('back-restored-english', function(s) return s.url:find('English%%20Movies/$') and s.count == 1 end) click(735,120) end)
at(6.8, function() check('software-category', function(s) return s.group == 'Software' end) click(60,280) end)
at(7.5, function() check('software-file-list', function(s) return s.plain and s.count == 1 end) end)
at(8.0, function() mp.commandv('script-message','rmm-selftest','all','1360','800') end)
at(9.0, function() mp.commandv('script-message','rmm-selftest','all','2560','1440') end)
at(10.0, function() mp.commandv('quit') end)
`);
const log = path.join(root, 'packaging/out/rmm-step4.log');
const worker = spawn(process.execPath, [path.join(root, 'rmm-flix/tmdb_worker.mjs')], { env, stdio: 'ignore', windowsHide: true });
try {
  let ready = false;
  for (let n = 0; n < 50; n++) {
    try { ready = (await fetch(`http://127.0.0.1:${port}/health`)).ok; } catch {}
    if (ready) break;
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  assert.ok(ready, 'worker did not become ready');
  await fetch(`http://127.0.0.1:${port}/browse/categories`);
  const args = [`--config-dir=${path.join(app, 'config')}`, `--watch-later-dir=${path.join(temp, 'watch_later')}`,
    `--demuxer-cache-dir=${path.join(temp, 'mpv_cache')}`, '--load-scripts=no',
    `--script=${path.join(app, 'config/scripts/uosc')}`, `--script=${path.join(app, 'config/scripts/thumbfast.lua')}`,
    `--script=${path.join(root, 'rmm-flix/scripts/dhakaflix.lua')}`, `--script=${probe}`,
    '--script-opts=rmm-debug=yes', '--geometry=1360x800', '--ao=null', `--log-file=${log}`, '--msg-level=all=no'];
  const player = spawn(mpv, args, { cwd: root, env, stdio: 'ignore' });
  const timeout = setTimeout(() => player.kill(), 20000);
  const exit = await new Promise((resolve, reject) => { player.once('error', reject); player.once('exit', resolve); });
  clearTimeout(timeout);
  assert.equal(exit, 0);
  const text = fs.readFileSync(log, 'utf8');
  console.log(text.split(/\r?\n/).filter(line => /\[probe\].*(?:PASS|FAIL)|summary|FAIL .*\[/.test(line)).join('\n'));
  assert.doesNotMatch(text, /FAIL |rmm-selftest aborted|Lua error|stack traceback/);
  assert.equal((text.match(/\[probe\] PASS /g) || []).length, 10);
  assert.equal((text.match(/summary pass=197 fail=0/g) || []).length, 2);
  console.log('Windows mpv + real worker browser smoke: PASS (not physical mouse or visual verification)');
} finally {
  worker.kill(); gateway.closeAllConnections(); gateway.close();
  // Keep isolated scratch data for diagnosis; no installed user data is touched.
}
