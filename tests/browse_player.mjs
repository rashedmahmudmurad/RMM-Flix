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
const downloadSmoke = process.argv.includes('--downloads');
const clipboardSmoke = process.argv.includes('--clipboard');
const cardSmoke = process.argv.includes('--cards');
if (downloadSmoke && clipboardSmoke) throw new Error('Run download and clipboard smoke checks separately');
const mpv = process.argv.slice(2).find(arg => !arg.startsWith('--')) || path.join(root, 'packaging/out/bootstrap-check/mpv-20261210-afd386480c/mpv.com');
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'rmm-browse-player-'));
async function listenFetchable(server) {
  // Windows may allocate a port that fetch explicitly blocks (e.g. 2049/4045).
  for (;;) {
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    try {
      const response = await fetch(`http://127.0.0.1:${server.address().port}/`, { method: 'HEAD', signal: AbortSignal.timeout(2000) });
      await response.body?.cancel(); return;
    } catch (error) {
      server.closeAllConnections(); await new Promise(resolve => server.close(resolve));
      if (error.cause?.message !== 'bad port') throw error;
      console.log('Fixture skipped fetch-blocked port');
    }
  }
}
// A valid, silent eight-second WAV served under a video filename: tests actual local playback without codec downloads.
const wave = Buffer.alloc(44 + 512 * 1024);
wave.write('RIFF'); wave.writeUInt32LE(wave.length - 8, 4); wave.write('WAVEfmt ', 8);
wave.writeUInt32LE(16, 16); wave.writeUInt16LE(1, 20); wave.writeUInt16LE(1, 22);
wave.writeUInt32LE(8000, 24); wave.writeUInt32LE(16000, 28); wave.writeUInt16LE(2, 32); wave.writeUInt16LE(16, 34);
wave.write('data', 36); wave.writeUInt32LE(wave.length - 44, 40);
const subtitle = Buffer.from('1\n00:00:00,000 --> 00:00:01,000\nFixture subtitle\n');
const anchor = (href, name) => `<a href="${href}">${name}</a>`;
const gateway = http.createServer((req, res) => {
  if (/\.(mp4|srt)$/.test(req.url)) {
    const bytes = req.url.endsWith('.srt') ? subtitle : wave;
    res.writeHead(200, { 'Content-Length': bytes.length, 'Content-Type': 'application/octet-stream' });
    if (req.method === 'HEAD') return res.end();
    if (req.url === '/slow.mp4') {
      let position = 0;
      const timer = setInterval(() => { const end = Math.min(bytes.length, position + 2048); res.write(bytes.subarray(position, end)); position = end;
        if (position === bytes.length) { clearInterval(timer); res.end(); } }, 30);
      res.on('close', () => clearInterval(timer)); return;
    }
    return res.end(bytes);
  }
  res.setHeader('Content-Type', 'text/html');
  const pages = {
    '/index.html': anchor('/English%20Movies/', 'Movies') + anchor('/Software/', 'Software'),
    '/': anchor('/English%20Movies/', 'English Movies') + anchor('/Software/', 'Software'),
    '/English%20Movies/': anchor('(2026)/', '(2026)'),
    '/English%20Movies/(2026)/': anchor('Example/', 'Example'),
    '/English%20Movies/(2026)/Example/': anchor('unexpected-picture.jpg', 'unexpected-picture.jpg') + anchor('Example.mp4', 'Example.mp4') + anchor('Example.srt', 'Example.srt'),
    '/Software/': anchor('Setup.exe', 'Setup.exe'),
  };
  res.end(pages[req.url] || '');
});
await listenFetchable(gateway);
const free = http.createServer((_request, response) => response.end('port ready'));
await listenFetchable(free);
const port = free.address().port;
await new Promise(resolve => free.close(resolve));
const env = { ...process.env, DFX_TEST_GUARD: '1', DFX_DATA_DIR: path.join(temp, 'data'),
  USERPROFILE: path.join(temp, 'profile'),
  DFX_CACHE_DIR: path.join(temp, 'cache'), DFX_HOME_DIR: path.join(temp, 'home'),
  DFX_PORT: String(port), DFX_NODE: process.execPath, DFX_TMDB_API_KEY: '', DFX_TMDB_READ_TOKEN: '',
  RMM_FIXTURE_GATEWAY_URL: `http://127.0.0.1:${gateway.address().port}/` };
for (const dir of [env.DFX_DATA_DIR, env.DFX_CACHE_DIR, env.DFX_HOME_DIR]) fs.mkdirSync(dir, { recursive: true });
fs.writeFileSync(path.join(env.DFX_DATA_DIR, 'config.json'), JSON.stringify({ tmdbEnabled: false }));
const probe = path.join(temp, 'probe.lua');
fs.writeFileSync(probe, `
local pending = {}
local function at(t, fn) pending[#pending + 1] = { t, fn } end
local function click(x,y) mp.commandv('mouse', tostring(x), tostring(y), '0') end
local function check(name, fn)
  local state = mp.get_property_native('user-data/rmm/browser') or {}
  local ok, result = pcall(fn, state)
  mp.msg.info((ok and result and 'PASS ' or 'FAIL ') .. name)
end
at(0.5, function() click(235,23) end)
at(1.1, function() check('browse-loaded', function(s) return s.group == 'Movies' and s.count == 11 and not s.loading and s.error == '' end) end)
at(1.2, function() click(100,120) end)
at(1.8, function() check('movies-category', function(s) return s.group == 'Movies' and s.count == 1 end) click(60,280) end)
at(2.4, function() check('english-folder', function(s) return s.url:find('English%%20Movies/$') and s.count == 1 end) click(60,280) end)
at(3.0, function() check('year-folder', function(s) return s.url:find('/%(2026%)/$') and s.count == 1 end) click(225,302) end)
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
${downloadSmoke ? `
local function dlcheck(name, fn)
  local s = mp.get_property_native('user-data/rmm/downloads') or {}
  local ok, result = pcall(fn, s)
  mp.msg.info((ok and result and 'PASS ' or 'FAIL ') .. name)
end
at(9.5, function() mp.commandv('keypress','j') end)
at(9.8, function() click(35,23) end)
at(10.2, function() click(100,120) end)
at(10.6, function() click(60,280) end)
at(11.0, function() click(60,280) end)
at(11.4, function() click(270,337) end)
at(11.9, function() dlcheck('download-file-chooser', function(s) return s.kind == 'download' and s.files == 2 and s.checked == 1 and not s.loading end) click(400,315) end)
at(12.2, function() dlcheck('download-checkboxes', function(s) return s.checked == 2 end) click(900,580) end)
at(12.9, function() dlcheck('downloads-queued-from-ui', function(s) return s.kind == 'downloads' and s.jobs == 2 end) end)
at(13.1, function() click(920,373) end)
at(13.35, function() click(600,320) end)
local position = 0
at(13.6, function() dlcheck('downloaded-file-playback', function() position = mp.get_property_number('time-pos',0) return position > 0 end) end)
at(13.8, function() mp.commandv('keypress','Ctrl+j') end)
at(14.3, function() dlcheck('downloads-Ctrl-J-during-playback', function(s) return s.kind == 'downloads' and mp.get_property_number('time-pos',0) > position end) end)
at(14.45, function() click(900,252) end)
at(15.0, function() dlcheck('download-pause-button', function(s) return s.job_state and s.job_state['During playback.mp4']=='paused' end) end)
at(15.1, function() click(900,252) end)
at(15.7, function() dlcheck('download-resume-button', function(s) return s.job_state and (s.job_state['During playback.mp4']=='queued' or s.job_state['During playback.mp4']=='checking' or s.job_state['During playback.mp4']=='downloading' or s.job_state['During playback.mp4']=='completed') end) end)
at(15.8, function() click(900,286) end)
at(16.4, function() dlcheck('download-cancel-button', function(s) return s.job_state and s.job_state['During playback.mp4']=='cancelled' end) end)
at(16.9, function() dlcheck('playback-continued-with-download', function(s) return s.jobs == 3 and mp.get_property_number('time-pos',0) > 3 end) end)
at(17.2, function() mp.commandv('quit') end)
` : clipboardSmoke ? `
local function cc(name, fn)
  local s = mp.get_property_native('user-data/rmm/downloads') or {}
  local ok, result = pcall(fn,s)
  mp.msg.info((ok and result and 'PASS ' or 'FAIL ') .. name)
end
at(9.5, function() click(35,23) end)
at(9.8, function() click(405,23) end)
at(10.2, function() click(100,120) end)
at(10.6, function() click(60,280) end)
at(11.0, function() click(60,280) end)
at(11.4, function() click(360,337) end)
at(12.5, function() cc('copy-direct-file-succeeded', function(s) return s.kind == 'copy' and s.copied and not s.copying and s.files == 1 end) end)
at(14.3, function() cc('copy-auto-closed', function(s) return s.kind == 'closed' end) click(360,337) end)
at(15.4, function() cc('copy-reopened-and-copied', function(s) return s.kind == 'copy' and s.copied end) mp.commandv('keypress','ESC') end)
at(15.8, function() cc('copy-Escape-closed', function(s) return s.kind == 'closed' end) end)
at(16.0, function() mp.commandv('quit') end)
` : cardSmoke ? `
at(9.6, function() click(35,23) end)
at(9.9, function() click(405,23) end)
at(10.4, function() click(100,120) end)
at(10.9, function() click(60,280) end)
at(11.4, function() click(60,280) end)
at(12.0, function() click(150,302) end)
at(12.7, function()
 check('only-video-in-mixed-folder',function(s) return s.url:find('/Example/$') and s.count==1 and s.total==1 end)
 mp.commandv('screenshot-to-file',[[${path.join(temp,'folder.png').replaceAll('\\','/')}]],'window')
 click(78,336)
end)
at(14.2, function()
 check('visible-folder-play-button',function() return (mp.get_property('path') or ''):find('/Example.mp4',1,true) and mp.get_property_number('time-pos',0)>0 end)
 mp.commandv('quit')
end)
` : "at(10.0, function() mp.commandv('quit') end)"}
local ready
ready = mp.add_periodic_timer(0.05, function()
  local w,h = mp.get_osd_size()
  if mp.get_property('user-data/orbit/ui','') == '' or w ~= 1360 or h ~= 800 then return end
  ready:kill()
  for _, call in ipairs(pending) do mp.add_timeout(call[1],call[2]) end
end)
`);
const log = path.join(root, downloadSmoke ? 'packaging/out/rmm-step5.log' : clipboardSmoke ? 'packaging/out/rmm-step6.log' : 'packaging/out/rmm-step4.log');
const worker = spawn(process.execPath, [path.join(root, 'rmm-flix/tmdb_worker.mjs')], { env, stdio: ['ignore', 'ignore', 'pipe'], windowsHide: true });
let workerErrors = '';
worker.stderr.on('data', chunk => { workerErrors += chunk; });
try {
  let ready = false;
  for (let n = 0; n < 50; n++) {
    try { ready = (await fetch(`http://127.0.0.1:${port}/health`)).ok; } catch {}
    if (ready) break;
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  assert.ok(ready, `worker did not become ready on port ${port}; exit=${worker.exitCode}; ${workerErrors}`);
  await fetch(`http://127.0.0.1:${port}/browse/categories`);
  const args = [`--config-dir=${path.join(app, 'config')}`, `--watch-later-dir=${path.join(temp, 'watch_later')}`,
    `--demuxer-cache-dir=${path.join(temp, 'mpv_cache')}`, '--load-scripts=no',
    `--script=${path.join(app, 'config/scripts/uosc')}`, `--script=${path.join(app, 'config/scripts/thumbfast.lua')}`,
    `--script=${path.join(root, 'rmm-flix/scripts/dhakaflix.lua')}`, `--script=${probe}`,
    '--script-opts=rmm-debug=yes', '--geometry=1360x800', '--ao=null', `--log-file=${log}`, '--msg-level=all=no'];
  if (cardSmoke) args.push('--image-display-duration=inf',path.join(root,'shared/about/tmdb_logo_blue_short.png'));
  fs.writeFileSync(log, '');
  const player = spawn(mpv, args, { cwd: root, env, stdio: 'ignore' });
  let playerStopped = false;
  player.once('exit', () => { playerStopped = true; });
  const slowStart = downloadSmoke ? (async () => {
    try {
      for (let n = 0; n < 220; n++) {
        if (playerStopped) return { error: 'Player stopped before playback check' };
        if (fs.readFileSync(log, 'utf8').includes('[probe] PASS downloaded-file-playback')) break;
        await new Promise(resolve => setTimeout(resolve, 100));
      }
      const response = await fetch(`http://127.0.0.1:${port}/download/start`, { method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ url: env.RMM_FIXTURE_GATEWAY_URL + 'slow.mp4', name: 'During playback.mp4' }) });
      return await response.json();
    } catch (error) { return { error: error.message }; }
  })() : null;
  const timeout = setTimeout(() => player.kill(), 25000);
  const exit = await new Promise((resolve, reject) => { player.once('error', reject); player.once('exit', resolve); });
  clearTimeout(timeout);
  assert.equal(exit, 0);
  const text = fs.readFileSync(log, 'utf8');
  console.log(text.split(/\r?\n/).filter(line => /\[probe\].*(?:PASS|FAIL)|summary|FAIL .*\[/.test(line)).join('\n'));
  const failures = text.split(/\r?\n/).filter(line => /FAIL |rmm-selftest aborted|Lua error|stack traceback|action=.* err:/.test(line));
  assert.deepEqual(failures, [], 'Player failures');
  assert.equal((text.match(/\[probe\] PASS /g) || []).length, downloadSmoke ? 19 : clipboardSmoke ? 14 : cardSmoke ? 12 : 10);
  if (cardSmoke) console.log('Folder screenshot:',path.join(temp,'folder.png'));
  assert.equal((text.match(/summary pass=203 fail=0/g) || []).length, 2);
  if (downloadSmoke) {
    assert.ok((await slowStart).job, 'background download start');
    const state = await (await fetch(`http://127.0.0.1:${port}/download/list`)).json();
    assert.equal(state.jobs.length, 3);
    for (const job of state.jobs) {
      if (job.name === 'During playback.mp4') {
        assert.equal(job.status, 'cancelled', job.error);
        assert.equal(fs.existsSync(job.destination + '.part'), false);
      } else {
        assert.equal(job.status, 'completed', job.error);
        assert.deepEqual(fs.readFileSync(job.destination), job.name.endsWith('.srt') ? subtitle : wave);
      }
    }
    console.log('Download UI: chooser/start/pause/resume/cancel/open/play and concurrent playback: PASS');
  }
  console.log('Windows mpv + real worker browser smoke: PASS (not physical mouse or visual verification)');
} finally {
  worker.kill(); gateway.closeAllConnections(); gateway.close();
  // Keep isolated scratch data for diagnosis; no installed user data is touched.
}
