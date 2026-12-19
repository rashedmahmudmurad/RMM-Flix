// RMM Flix home builder.
// Builds homepage rows from the existing TSV index plus real h5ai folder
// modification times (h5ai 'get' API). Read-only towards the gateway and the
// TSV. Writes only home.json and a resumable checkpoint (scan_state.json) in
// %LOCALAPPDATA%/RMMFlix/home. Dates are never invented: items without a
// gateway timestamp are left out of the time-ordered rows.
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import readline from 'node:readline';
import { execFile } from 'node:child_process';
import { DATA_DIR, CACHE_DIR, TEST_GUARD, loadConfig, indexPaths, homeDir, HOME_ROOT } from './dfx_paths.mjs';

// Per gateway (dfx_paths.mjs): the index written by indexer_tsv.mjs and this gateway's own homepage folder
// home\<gateway-key>\, so switching gateways keeps each gateway's homepage cache.
const CFG0 = loadConfig();
const IDX = indexPaths(CFG0.gatewayUrl);
const TSV_PATH = IDX.tsv;
const TSV_META = IDX.meta;
const OUT_DIR = homeDir(CFG0.gatewayUrl);
const HOME_FILE = path.join(OUT_DIR, 'home.json');
const STATE_FILE = path.join(OUT_DIR, 'scan_state.json');
const LAST_FILE = path.join(OUT_DIR, 'last_pass.json');
const LOCK_FILE = path.join(OUT_DIR, 'builder.lock');
const ONCE = process.argv.includes('--once');
// The homepage is stamped with the gateway it was built for; the player ignores one built for another gateway.
const GATEWAY_URL = loadConfig().gatewayUrl;
const ROW_LIMIT = 30;
const PASS_INTERVAL = Number(process.env.DFX_HOME_INTERVAL_MS) || 20 * 60 * 1000;
const RETRY_INTERVAL = 2 * 60 * 1000;
// While the index is still being built, its status is checked this often so the homepage is rebuilt as soon as indexing
// ends (DFX_HOME_POLL_MS: tests only).
const INDEX_POLL = (TEST_GUARD && Number(process.env.DFX_HOME_POLL_MS)) || 5000;
const NEW_FOLDER_LIMIT = 40;
const CONCURRENCY = 4;
const VIDEO_RE = /\.(mkv|mp4|avi|mov|webm|m4v|ts|wmv|flv)$/i;
const MOVIE_CAT = /movies/i;
const TV_CAT = /series|documentary|tv shows/i;
// Anime categories (e.g. "Anime & Cartoon TV Series") are series too, but get their own homepage row.
const ANIME_CAT = /anime/i;
// Dual/multi-audio is only known from release names (the index has no track data). Reliable markers:
// "Dual Audio"/"Dual-Audio"/"DualAudio", "Multi Audio", "Tri/Triple Audio", a "[Dual]" tag, or two+
// audio languages joined together ("[Hindi-Eng-Jap]", "HIN-ENG", "Tamil + Telugu"). "Dubbed" alone is a
// single replaced track and does not count.
const DUAL_RE = /(?<![a-z])(?:dual|multi|tri|triple)[\s._-]*audio|[\[(]\s*dual\s*[\])]/i;
const AUDIO_LANGS = new Set('hin hindi eng english tam tamil tel telugu mal malayalam kan kannada jap jpn japanese kor korean bengali bangla urdu chinese mandarin spanish french german italian russian'.split(' '));
const LANG_PAIR = /(?<![a-z])([a-z]+)\s*[-+&\/]\s*(?=([a-z]+)(?![a-z]))/gi;
// "Hindi-Eng Subs" / "Tamil-Hindi dubbed" describe subtitles or a single dub, not two audio tracks
const PAIR_TAIL_NOT_AUDIO = /^[\s._-]*(?:subs?|subtitles?|dub|dubbed)(?![a-z])/i;
function isDual(s) {
  s = String(s || '');
  if (DUAL_RE.test(s)) return true;
  for (const m of s.matchAll(LANG_PAIR)) {
    if (!AUDIO_LANGS.has(m[1].toLowerCase()) || !AUDIO_LANGS.has(m[2].toLowerCase())) continue;
    if (PAIR_TAIL_NOT_AUDIO.test(s.slice(m.index + m[0].length + m[2].length))) continue;
    return true;
  }
  return false;
}
// Folder tags are unreliable (track probes: 9/9 file-tagged files were multi-track, only 9/19 files that
// relied on a folder tag were). A file is dual only by its own name; a folder is dual only when at least
// half of the video files under it are file-tagged (see countDualDirs / writeDualDirs).

fs.mkdirSync(OUT_DIR, { recursive: true });
migrateLegacyHome();

// 0.1.0 kept the homepage files directly in home\. They are moved into this gateway's folder only when they
// provably belong to it (gatewayUrl stamp, homepage server links all on this gateway's network, or this gateway's own index). All
// copies are verified byte for byte before any is committed, and the originals are removed only after that.
// Otherwise nothing is moved and the old files are left untouched.
function migrateLegacyHome() {
  // 0.1.0 kept a single homepage in data/home. Move it into this gateway's own folder once,
  // and only when it provably belongs to this gateway. builder.lock is never moved.
  if (process.env.DFX_HOME_DIR || !GATEWAY_URL) return;
  if (path.resolve(OUT_DIR) === path.resolve(HOME_ROOT)) return;
  const names = ['home.json', 'scan_state.json', 'last_pass.json'];
  const src = (n) => path.join(HOME_ROOT, n);
  const dst = (n) => path.join(OUT_DIR, n);
  const tmp = (n) => dst(n) + '.migrate-' + process.pid + '.tmp';
  for (const f of fs.readdirSync(OUT_DIR)) {
    const m = /\.migrate-(\d+)\.tmp$/.exec(f);
    if (m && (Number(m[1]) === process.pid || !pidAlive(Number(m[1])))) { try { fs.unlinkSync(path.join(OUT_DIR, f)); } catch {} }
  }
  const have = names.filter((n) => fs.existsSync(src(n)));
  if (!have.length) return;
  const same = (n) => { try { return fs.readFileSync(src(n)).equals(fs.readFileSync(dst(n))); } catch { return false; } };
  const done = have.filter((n) => fs.existsSync(dst(n)));
  const resuming = done.length > 0 && done.every(same);
  if (done.length && !resuming) {
    console.log('home migration: this gateway already has its own homepage data; the old files are left untouched');
    return;
  }
  if (!resuming) {
    if (!have.includes('home.json') && !have.includes('scan_state.json')) return;
    const why = legacyHomeRefusal(have, src);
    if (why) { console.log(`home migration: ${why}; nothing moved`); return; }
  }
  const todo = have.filter((n) => !done.includes(n));
  for (const n of todo) {
    fs.copyFileSync(src(n), tmp(n));
    if (!fs.readFileSync(src(n)).equals(fs.readFileSync(tmp(n)))) {
      for (const k of todo) { try { fs.unlinkSync(tmp(k)); } catch {} }
      console.log(`home migration: the copy of ${n} did not verify; nothing moved`);
      return;
    }
  }
  for (const n of todo) fs.renameSync(tmp(n), dst(n));
  const moved = [];
  for (const n of have) { if (same(n)) { try { fs.unlinkSync(src(n)); moved.push(n); } catch {} } }
  console.log(`home migration: ${moved.join(', ') || 'nothing'} ${resuming ? 'finished moving' : 'moved'} to ${OUT_DIR} after verification`);
}

// '' when the legacy homepage belongs to this gateway, otherwise the reason it is left alone.
// Ownership comes from a gateway stamp, from the homepage's server links (all on this gateway's
// network), or from this gateway's own (migrated) index. scan_state.json may hold no links at all.
function legacyHomeRefusal(have, src) {
  const normGw = (u) => String(u || '').trim().replace(/\/?$/, '/');
  const gw = normGw(GATEWAY_URL);
  let gwHost = '';
  try { gwHost = new URL(gw).hostname.toLowerCase(); } catch {}
  const v4 = /^\d{1,3}(\.\d{1,3}){3}$/;
  const onNet = (h) => {
    if (!h || !gwHost) return false;
    if (h === gwHost) return true;
    if (CFG0.serverHosts.length) return CFG0.serverHosts.includes(h);
    if (v4.test(gwHost) && v4.test(h)) return gwHost.split('.').slice(0, 3).join('.') === h.split('.').slice(0, 3).join('.');
    const dom = gwHost.split('.').slice(-2).join('.');
    return !v4.test(h) && (h === dom || h.endsWith('.' + dom));
  };
  let owned = false;
  for (const n of ['home.json', 'scan_state.json']) {
    if (!have.includes(n)) continue;
    const text = fs.readFileSync(src(n), 'utf8');
    let j;
    try { j = JSON.parse(text); } catch { return `${n} is unreadable`; }
    const stamp = j && typeof j.gatewayUrl === 'string' && j.gatewayUrl ? normGw(j.gatewayUrl) : null;
    if (stamp !== null && stamp !== gw) return `${n} belongs to ${stamp}`;
    const hosts = new Set([...text.matchAll(/https?:\/\/([a-z0-9.-]+)/gi)].map((m) => m[1].toLowerCase()));
    const foreign = [...hosts].filter((h) => !onNet(h));
    if (foreign.length) return `${n} links to servers not on this gateway's network (${foreign.slice(0, 3).join(', ')})`;
    if (stamp === gw || (n === 'home.json' && hosts.size)) owned = true;
  }
  if (!owned) {
    try { const m = JSON.parse(fs.readFileSync(IDX.meta, 'utf8')); if (m && typeof m.gatewayUrl === 'string' && normGw(m.gatewayUrl) === gw) owned = true; } catch {}
  }
  return owned ? '' : 'nothing shows which gateway it belongs to (no gateway stamp, no server links and no index for this gateway)';
}

const dec = (s) => { try { return decodeURIComponent(s); } catch { return s; } };
const norm = (s) => String(s || '').toLowerCase().replace(/&/g, ' and ').replace(/[^a-z0-9]+/g, ' ').trim();

function writeAtomic(file, text) {
  fs.writeFileSync(file + '.tmp', text);
  fs.renameSync(file + '.tmp', file);
}

function pidAlive(pid) {
  try { process.kill(pid, 0); return true; } catch { return false; }
}

function takeLock() {
  try {
    const old = JSON.parse(fs.readFileSync(LOCK_FILE, 'utf8'));
    if (old && old.pid && old.pid !== process.pid && pidAlive(old.pid)) return false;
  } catch {}
  fs.writeFileSync(LOCK_FILE, JSON.stringify({ pid: process.pid, at: Date.now() }));
  return true;
}

function releaseLock() {
  try {
    const cur = JSON.parse(fs.readFileSync(LOCK_FILE, 'utf8'));
    if (cur.pid === process.pid) fs.unlinkSync(LOCK_FILE);
  } catch {}
}

// ---- checkpoint -------------------------------------------------------------
function loadState() {
  try {
    const s = JSON.parse(fs.readFileSync(STATE_FILE, 'utf8'));
    if (s && s.version === 1 && s.times && s.fetched) return { extra: {}, ...s };
  } catch {}
  return { version: 1, times: {}, fetched: {}, extra: {} };
}
const state = loadState();
let stateTimer = null;
function saveStateNow() {
  if (stateTimer) { clearTimeout(stateTimer); stateTimer = null; }
  // Never create a checkpoint that holds nothing: it would also look like this gateway's own homepage data to
  // migrateLegacyHome and block a later migration of the 0.1.0 homepage.
  const empty = (o) => !o || !Object.keys(o).length;
  if (!fs.existsSync(STATE_FILE) && empty(state.times) && empty(state.fetched) && empty(state.extra)) return;
  try { writeAtomic(STATE_FILE, JSON.stringify(state)); } catch {}
}
function saveStateSoon() {
  if (!stateTimer) stateTimer = setTimeout(saveStateNow, 1500);
}

// ---- h5ai API ---------------------------------------------------------------
async function h5aiList(origin, encPath) {
  const body = new URLSearchParams({ action: 'get', 'items[href]': encPath, 'items[what]': '1' }).toString();
  for (let attempt = 0; attempt < 2; attempt++) {
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), 8000);
    try {
      const res = await fetch(origin + '/_h5ai/public/index.php', {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body,
        signal: ctrl.signal,
      });
      if (res.ok) {
        const j = await res.json();
        if (j && Array.isArray(j.items)) return j.items;
      }
    } catch {
    } finally {
      clearTimeout(timer);
    }
  }
  return null;
}

function mergeTimes(host, items) {
  for (const it of items) {
    if (it && typeof it.href === 'string' && Number(it.time) > 0) state.times[host + dec(it.href)] = Number(it.time);
  }
}

async function pool(tasks, n) {
  let i = 0;
  await Promise.all(Array.from({ length: Math.min(n, tasks.length) }, async () => {
    while (i < tasks.length) { const t = tasks[i++]; await t(); }
  }));
}

// ---- classification ---------------------------------------------------------
function resOf(s) {
  if (/2160p|\b4k\b|\buhd\b/i.test(s)) return '2160p';
  if (/1080p/i.test(s)) return '1080p';
  if (/720p/i.test(s)) return '720p';
  if (/\b(480p|360p|576p|240p)\b/i.test(s)) return 'low';
  return '';
}

// Higher is better; used only to pick one copy per resolution.
function releaseScore(name) {
  const s = name.replace(/\.[a-z0-9]{2,4}$/i, '');
  let sc = 0;
  if (/blu-?ray|bdrip|brrip/i.test(s)) sc += 40;
  else if (/web-?dl|amzn|nf-web|hmax|dsnp|atvp/i.test(s)) sc += 30;
  else if (/webrip|\bweb\b/i.test(s)) sc += 25;
  else if (/hdrip|dvdrip|hdtv/i.test(s)) sc += 15;
  if (/\b(hd)?(cam|tc|ts)\b|telesync|pre-?dvd/i.test(s)) sc -= 60;
  if (/esub|msub|subs/i.test(s)) sc += 5;
  if (/dual audio|multi audio/i.test(s)) sc += 3;
  return sc;
}

// Movie folder name -> grouping key. Requires a year; otherwise not grouped.
function parseMovieDir(name) {
  const n = name.replace(/^#/, '').replace(/^\d{1,3}\.\s+/, '').trim();
  let m = n.match(/^(.+?)\s*\(((?:19|20)\d{2})[^)]*\)/);
  if (!m) m = n.match(/^(.+?)[\s._-]+((?:19|20)\d{2})\b/);
  if (!m) return null;
  const title = m[1].replace(/[._]+/g, ' ').replace(/\s+/g, ' ').trim();
  const key = norm(title);
  if (key.length < 2) return null;
  return { title, year: Number(m[2]), key: key + '|' + m[2] + (/\b3d\b/i.test(n) ? '|3d' : '') };
}

function registerDir(map, host, origin, enc, depth, kind) {
  const key = host + '/' + enc.slice(0, depth).map(dec).join('/') + '/';
  let c = map.get(key);
  if (!c) {
    c = { key, kind, host, origin, enc: '/' + enc.slice(0, depth).join('/') + '/' };
    map.set(key, c);
  }
  return c;
}

function newModel(mtime) {
  return {
    mtime, groups: new Map(), series: new Map(), containers: new Map(), parents: new Map(), allDirs: new Set(), seen: new Set(), dualDirs: new Set(), uhd: new Map(),
    counts: { videos: 0, movieFiles: 0, hidden: 0, untagged: 0, tvFiles: 0, newFiles: 0, newSeries: 0 },
  };
}

function addCandidate(m, p, res, cand, rank) {
  if (m.seen.has(cand.url)) return;
  m.seen.add(cand.url);
  let g = m.groups.get(p.key);
  if (!g) {
    g = { key: p.key, title: p.title, year: p.year, best: {}, bestDual: {}, copies: 0, dirKeys: new Set(), top250: null, threeD: p.key.endsWith('|3d') };
    m.groups.set(p.key, g);
  }
  g.copies++;
  g.dirKeys.add(cand.dirKey);
  if (rank && (!g.top250 || rank < g.top250)) g.top250 = rank;
  const cur = g.best[res];
  if (!cur || cand.score > cur.score || (cand.score === cur.score && cand.url < cur.url)) g.best[res] = cand;
  if (cand.dual) {
    const cd = g.bestDual[res];
    if (!cd || cand.score > cd.score || (cand.score === cd.score && cand.url < cd.url)) g.bestDual[res] = cand;
  }
}

function addMovieFile(m, host, origin, url, enc, segs, cat) {
  const file = segs[segs.length - 1];
  const dirName = segs[segs.length - 2];
  m.counts.movieFiles++;
  // the file's own tag wins: a 720p file inside a "... 1080p" folder is a 720p release
  const res = resOf(file) || resOf(dirName);
  if (res !== '1080p' && res !== '720p') {
    if (res) m.counts.hidden++; else m.counts.untagged++;
    // 4K releases stay off the homepage rows; they are kept only for the library view's 4K filter
    if (res === '2160p') addUhdFile(m, host, url, segs);
    return;
  }
  const p = parseMovieDir(dirName);
  const dirDepth = segs.length - 1;
  if (!p || dirDepth < 3) return;
  const dirKey = host + '/' + segs.slice(0, dirDepth).join('/') + '/';
  registerDir(m.containers, host, origin, enc, dirDepth - 1, 'movie');
  registerDir(m.parents, host, origin, enc, dirDepth - 2, 'parent');
  const rm = /imdb top-?250/i.test(cat) ? dirName.match(/^(\d{1,3})\./) : null;
  // a file naming a different year is a misplaced release ("MCA-Middle Class Ambala (2019)" inside the
  // 2017 "MCA-Middle Class Abbayi" folder): never promote it as this title's dual-audio copy
  const fileYears = file.match(/(?<!\d)(?:19|20)\d{2}(?!\d)/g);
  const yearOk = !fileYears || !p.year || fileYears.some((y) => Number(y) === p.year);
  // only the file's own name counts: a "[Dual Audio]" folder often holds single-track files
  addCandidate(m, p, res, { url, title: file, folder: '/' + segs.join('/'), server: host, dirKey, score: releaseScore(file), dual: yearOk && isDual(file) }, rm ? Number(rm[1]) : null);
}

// One 4K copy per movie (same grouping key as the 1080p/720p versions). No timestamps are looked up for it.
function addUhdFile(m, host, url, segs) {
  const p = parseMovieDir(segs[segs.length - 2]);
  if (!p || segs.length - 1 < 3 || p.key.endsWith('|3d')) return;
  const file = segs[segs.length - 1];
  if (/1080p|720p/i.test(file)) return; // "1080p UHD BluRay" is not a 4K release
  const c = { url, title: file, folder: '/' + segs.join('/'), server: host, score: releaseScore(file), dual: isDual(file) };
  const cur = m.uhd.get(p.key);
  if (!cur || c.score > cur.c.score || (c.score === cur.c.score && c.url < cur.c.url)) m.uhd.set(p.key, { p, c });
}

function registerSeries(m, host, origin, enc, segs, idx, cat) {
  const key = host + '/' + segs.slice(0, idx + 1).join('/') + '/';
  let s = m.series.get(key);
  if (!s) {
    const name = segs[idx];
    const ym = name.match(/((?:19|20)\d{2})/);
    s = {
      key, name, cat, server: host, episodes: 0, dualEps: 0, anime: ANIME_CAT.test(cat || ''),
      title: name.replace(/\s*\(.*$/, '').replace(/^#/, '').replace(/[._]+/g, ' ').trim() || name,
      year: ym ? Number(ym[1]) : null,
      url: origin + '/' + enc.slice(0, idx + 1).join('/') + '/',
      folder: '/' + segs.slice(0, idx).join('/') + '/',
      quality: /1080p/i.test(name) ? '1080p' : (/720p/i.test(name) ? '720p' : ''),
    };
    m.series.set(key, s);
    registerDir(m.containers, host, origin, enc, idx, 'tv');
    if (idx - 1 >= 1) registerDir(m.parents, host, origin, enc, idx - 1, 'parent');
  }
  return s;
}

// per-folder counts of video files and of file-tagged dual files, for every ancestor folder of a video
function countDualDirs(m, host, segs) {
  if (!m.dirStats) m.dirStats = new Map();
  const tagged = isDual(segs[segs.length - 1]);
  for (let k = 2; k < segs.length; k++) {
    const key = host + '/' + segs.slice(0, k).join('/') + '/';
    let st = m.dirStats.get(key);
    if (!st) { st = { total: 0, tagged: 0 }; m.dirStats.set(key, st); }
    st.total++;
    if (tagged) st.tagged++;
  }
}

async function buildModel(mtime) {
  const m = newModel(mtime);
  const rl = readline.createInterface({ input: fs.createReadStream(TSV_PATH, { encoding: 'utf8' }), crlfDelay: Infinity });
  for await (const line of rl) {
    const isV = line.startsWith('V\t');
    if (!isV && !line.startsWith('D\t')) continue;
    const cols = line.split('\t');
    const url = (cols[5] || '').trim();
    let u;
    try { u = new URL(url); } catch { continue; }
    const enc = u.pathname.split('/').filter(Boolean);
    const segs = enc.map(dec);
    if (!isV) { m.allDirs.add(u.host + '/' + segs.join('/') + '/'); continue; }
    m.counts.videos++;
    if (enc.length < 3) continue;
    m.allDirs.add(u.host + '/' + segs.slice(0, -1).join('/') + '/');
    countDualDirs(m, u.host, segs);
    const cat = segs[1];
    if (ANIME_CAT.test(cat) || TV_CAT.test(cat)) {
      m.counts.tvFiles++;
      for (let i = 2; i < segs.length - 1; i++) {
        if (/\([^)]*(?:19|20)\d{2}/.test(segs[i])) {
          const s = registerSeries(m, u.host, u.origin, enc, segs, i, cat);
          s.episodes++;
          if (isDual(segs[segs.length - 1])) s.dualEps++; // the episode file's own name only
          break;
        }
      }
    } else if (MOVIE_CAT.test(cat)) {
      addMovieFile(m, u.host, u.origin, url, enc, segs, cat);
    }
  }
  return m;
}

// ---- gateway timestamps ---------------------------------------------------
// Parents are listed every pass (one call each, returns the container times).
// A container is re-listed only when its own mtime changed since the checkpoint.
async function refreshTimes(m) {
  let calls = 0, failed = 0;
  const run = async (c) => {
    calls++;
    const items = await h5aiList(c.origin, c.enc);
    if (!items) { failed++; return null; }
    mergeTimes(c.host, items);
    return items;
  };
  await pool([...m.parents.values()].map((p) => () => run(p)), CONCURRENCY);
  const due = [...m.containers.values()].filter((c) => {
    const f = state.fetched[c.key];
    const t = state.times[c.key];
    return !f || (t && f.selfTime !== t);
  });
  await pool(due.map((c) => async () => {
    if (await run(c)) {
      state.fetched[c.key] = { at: Date.now(), selfTime: state.times[c.key] || null };
      saveStateSoon();
    }
  }), CONCURRENCY);
  return { parents: m.parents.size, containers: m.containers.size, containersDue: due.length, calls, failed };
}

// Folders the gateway lists but the TSV does not have yet (uploaded after the last index).
async function discoverNew(m) {
  for (const k of Object.keys(state.extra)) if (m.allDirs.has(k)) delete state.extra[k];
  const cands = [];
  for (const [k, t] of Object.entries(state.times)) {
    if (!k.endsWith('/') || m.allDirs.has(k)) continue;
    const c = m.containers.get(k.slice(0, k.lastIndexOf('/', k.length - 2) + 1));
    if (c) cands.push({ k, t, c });
  }
  cands.sort((a, b) => b.t - a.t);
  const movies = [];
  const tvCount = { tv: 0, anime: 0 };
  for (const x of cands) {
    const name = x.k.slice(x.k.lastIndexOf('/', x.k.length - 2) + 1, -1);
    const encParts = x.c.enc.split('/').filter(Boolean).concat(encodeURIComponent(name));
    const segParts = encParts.map(dec);
    if (x.c.kind === 'tv') {
      const kind = ANIME_CAT.test(segParts[1] || '') ? 'anime' : 'tv';
      if (tvCount[kind] >= ROW_LIMIT) continue;
      tvCount[kind]++;
      if (!m.series.has(x.k)) { registerSeries(m, x.c.host, x.c.origin, encParts, segParts, encParts.length - 1, segParts[1] || ''); m.counts.newSeries++; }
    } else if (movies.length < NEW_FOLDER_LIMIT && parseMovieDir(name) && /1080p|720p/i.test(name)) {
      movies.push({ ...x, segParts, encPath: '/' + encParts.join('/') + '/' });
    }
  }
  let fetched = 0;
  await pool(movies.map((x) => async () => {
    const ex = state.extra[x.k];
    if (ex && ex.time === x.t) return;
    const items = await h5aiList(x.c.origin, x.encPath);
    fetched++;
    if (!items) return;
    mergeTimes(x.c.host, items);
    const dirPath = x.k.slice(x.c.host.length);
    const files = items
      .filter((it) => typeof it.href === 'string' && VIDEO_RE.test(it.href) && dec(it.href).startsWith(dirPath) && dec(it.href).indexOf('/', dirPath.length) < 0)
      .map((it) => it.href);
    state.extra[x.k] = { time: x.t, files };
    saveStateSoon();
  }), CONCURRENCY);
  for (const x of movies) {
    const ex = state.extra[x.k];
    if (!ex) continue;
    for (const href of ex.files) {
      const enc = href.split('/').filter(Boolean);
      const before = m.seen.size;
      addMovieFile(m, x.c.host, x.c.origin, x.c.origin + href, enc, enc.map(dec), x.segParts[1] || '');
      if (m.seen.size > before) m.counts.newFiles++;
    }
  }
  return { newMovieFolders: movies.length, newFolderFetches: fetched };
}

// ---- output ---------------------------------------------------------------
function slimVersion(c) {
  const v = { url: c.url, title: c.title, folder: c.folder, server: c.server };
  if (c.dual) v.dual = true;
  return v;
}

// Per resolution, a verified dual/multi-audio copy is preferred over a normal copy; otherwise the best
// normal release. Resolutions are never swapped (a dual 720p does not replace a normal 1080p).
function finalizeMovie(g) {
  const versions = {};
  for (const res of ['1080p', '720p']) {
    const c = g.bestDual[res] || g.best[res];
    if (c) versions[res] = slimVersion(c);
  }
  if (!versions['1080p'] && !versions['720p']) return null;
  let time = null;
  for (const k of g.dirKeys) { const t = state.times[k]; if (t && (!time || t > time)) time = t; }
  const dual = !!((versions['1080p'] && versions['1080p'].dual) || (versions['720p'] && versions['720p'].dual));
  return { type: 'movie', key: g.key, title: g.title, year: g.year, time, top250: g.top250, copies: g.copies, threeD: g.threeD, versions, dual: dual || undefined };
}

// 1080p/720p versions restricted to dual-audio copies (used only by the Dual Audio row)
function dualVersionsOf(g) {
  const v = {};
  if (g.bestDual['1080p']) v['1080p'] = slimVersion(g.bestDual['1080p']);
  if (g.bestDual['720p']) v['720p'] = slimVersion(g.bestDual['720p']);
  return (v['1080p'] || v['720p']) ? v : null;
}

// at least half of its episode files are tagged dual by their own names (the folder's tag is not trusted)
const seriesIsDual = (s) => s.dualEps > 0 && s.dualEps * 2 >= s.episodes;

function seriesOut(s) {
  return { type: 'series', key: s.key, title: s.title, name: s.name, year: s.year, time: state.times[s.key] || null, url: s.url, folder: s.folder, server: s.server, quality: s.quality, episodes: s.episodes, anime: s.anime || undefined, dual: seriesIsDual(s) || undefined };
}

// The same series at the same quality in several folders (one dual, one normal): rows keep the dual one.
function preferDualSeries(shows) {
  const groups = new Map();
  for (const x of shows) {
    const k = norm(x.title) + '|' + (x.year || '') + '|' + (x.quality || '') + '|' + (x.anime ? 'a' : 't');
    if (!groups.has(k)) groups.set(k, []);
    groups.get(k).push(x);
  }
  const drop = new Set();
  for (const list of groups.values()) {
    if (list.length < 2 || !list.some((x) => x.dual)) continue;
    for (const x of list) if (!x.dual) drop.add(x);
  }
  return { kept: shows.filter((x) => !drop.has(x)), dropped: drop.size };
}

// ---- full catalog for the player's library views (Home / Movies / TV Series / Anime and the sidebar filters) ----
// The same model as the homepage rows, but every title: grouped movies (4K / 1080p / 720p versions) and series
// (anime by category, as the Anime row). Built from the local index only: no network and no TMDB work.
// Compact entries; the player derives titles, folders and servers from the URLs:
//   movie  { t:'m', k, n, y, ti, v:{ '4K'|'1080p'|'720p': [url, dual 0|1] }, d, l }
//   series { t:'s'|'a', k, n, y, ti, u, q, e, d, l }
// l = audio flags from folder/file names only: b = Bengali/Bangla, e = English ("Eng Subs" does not count).
const LIBRARY_FILE = path.join(OUT_DIR, 'library.json');
const BN_RE = /(?<![a-z])(?:bangla|bengali)(?![a-z])/i;
const EN_RE = /(?<![a-z])(?:eng|english)(?![a-z])(?![\s._-]*(?:subs?|subtitles?)(?![a-z]))/i;
function langFlags(texts) {
  const s = texts.filter(Boolean).join(' | ');
  return (BN_RE.test(s) ? 'b' : '') + (EN_RE.test(s) ? 'e' : '');
}
let lastLibSig = null;
function writeLibrary(m, shows) {
  const out = [];
  const ver = (c) => [c.url, c.dual ? 1 : 0];
  const grouped = new Set();
  for (const g of m.groups.values()) {
    if (g.threeD) continue;
    const it = finalizeMovie(g);
    if (!it) continue;
    const v = {};
    const texts = [];
    const u = m.uhd.get(g.key);
    if (u) { v['4K'] = ver(u.c); texts.push(u.c.folder); grouped.add(g.key); }
    for (const res of ['1080p', '720p']) {
      const c = g.bestDual[res] || g.best[res];
      if (c) v[res] = ver(c);
      for (const x of [g.best[res], g.bestDual[res]]) if (x) texts.push(x.folder);
    }
    out.push({ t: 'm', k: g.key, n: g.title, y: g.year || 0, ti: it.time || 0, v, d: (it.dual || (u && u.c.dual)) ? 1 : 0, l: langFlags(texts) });
  }
  for (const [key, u] of m.uhd) {
    if (grouped.has(key)) continue;
    out.push({ t: 'm', k: key, n: u.p.title, y: u.p.year || 0, ti: 0, v: { '4K': ver(u.c) }, d: u.c.dual ? 1 : 0, l: langFlags([u.c.folder]) });
  }
  for (const s of shows) {
    const q = /2160p|\b4k\b|\buhd\b/i.test(s.name || '') ? '4K' : (s.quality || '');
    out.push({ t: s.anime ? 'a' : 's', k: s.key, n: s.title, y: s.year || 0, ti: s.time || 0, u: s.url, q, e: s.episodes || 0, d: s.dual ? 1 : 0, l: langFlags([s.folder, s.name]) });
  }
  out.sort((a, b) => (b.ti - a.ti) || (a.k < b.k ? -1 : a.k > b.k ? 1 : 0));
  const sig = JSON.stringify(out);
  if (sig === lastLibSig && fs.existsSync(LIBRARY_FILE)) return out.length;
  lastLibSig = sig;
  writeAtomic(LIBRARY_FILE, `{"version":1,"gatewayUrl":${JSON.stringify(GATEWAY_URL)},"generatedAt":${Date.now()},"tsvMtime":${Number(m.mtime) || 0},"items":${sig}}`);
  return out.length;
}

// The complete set of dual folders (movie, series, season, collection): at least half of the video
// files below are file-tagged. The player badges folders from this list only, never from a folder name.
const DUAL_DIRS_FILE = path.join(OUT_DIR, 'dual_dirs.json');
let lastDualSig = '';
try { lastDualSig = fs.readFileSync(DUAL_DIRS_FILE, 'utf8'); } catch {}
function writeDualDirs(m) {
  const dirs = [];
  for (const [k, st] of (m.dirStats || new Map())) if (st.tagged > 0 && st.tagged * 2 >= st.total) dirs.push(k);
  for (const s of m.series.values()) if (seriesIsDual(s) && !m.dirStats?.has(s.key)) dirs.push(s.key);
  const txt = JSON.stringify({ version: 2, dirs: dirs.sort() });
  if (txt === lastDualSig) return dirs.length;
  lastDualSig = txt;
  writeAtomic(DUAL_DIRS_FILE, txt);
  return dirs.length;
}

let lastSig = '';
try {
  const prev = JSON.parse(fs.readFileSync(HOME_FILE, 'utf8'));
  if (prev.gatewayUrl === GATEWAY_URL) lastSig = JSON.stringify(prev.rows);   // unstamped or other gateway: rewrite
} catch {}

function writeHome(m) {
  const movies = [];
  const dualOf = new Map();
  for (const g of m.groups.values()) {
    const it = finalizeMovie(g);
    if (!it) continue;
    movies.push(it);
    const dv = dualVersionsOf(g);
    if (dv) dualOf.set(it, dv);
  }
  const pref = preferDualSeries([...m.series.values()].map(seriesOut));
  const shows = pref.kept;
  const dualDirCount = writeDualDirs(m);
  let libraryTitles = 0;
  try { libraryTitles = writeLibrary(m, shows); } catch {}
  const byTime = (a, b) => (b.time - a.time) || (a.key < b.key ? -1 : 1);
  const timedMovies = movies.filter((x) => x.time).sort(byTime);
  const timedShows = shows.filter((x) => x.time).sort(byTime);
  const timedTv = timedShows.filter((x) => !x.anime);
  const timedAnime = timedShows.filter((x) => x.anime);
  const dualItems = timedMovies.filter((x) => dualOf.has(x)).map((x) => ({ ...x, versions: dualOf.get(x), dual: true }))
    .concat(timedShows.filter((x) => x.dual)).sort(byTime).slice(0, ROW_LIMIT);
  const uploaded = timedMovies.slice(0, ROW_LIMIT).concat(timedShows.slice(0, ROW_LIMIT)).sort(byTime).slice(0, ROW_LIMIT);
  const used = new Set(uploaded.map((x) => x.key));
  const recentMovies = timedMovies.filter((x) => !used.has(x.key)).slice(0, ROW_LIMIT);
  for (const x of recentMovies) used.add(x.key);
  const rows = [
    { id: 'uploaded', title: 'Trending', items: uploaded },   // newest / most recently updated (folder mtime from the h5ai API)
    { id: 'recent_movies', title: 'Recently Added Movies', items: recentMovies },
    { id: 'popular', title: 'Popular Movies (IMDb Top 250)', items: movies.filter((x) => x.top250).sort((a, b) => a.top250 - b.top250).slice(0, ROW_LIMIT) },
    { id: 'c1080', title: '1080p Collection', items: timedMovies.filter((x) => x.versions['1080p'] && !used.has(x.key)).slice(0, ROW_LIMIT) },
    { id: 'c720', title: '720p Collection', items: timedMovies.filter((x) => x.versions['720p'] && !used.has(x.key)).slice(0, ROW_LIMIT) },
    { id: 'dual', title: 'Dual Audio', items: dualItems },
    { id: 'tv', title: 'TV Series', items: timedTv.slice(0, ROW_LIMIT) },
    { id: 'anime', title: 'Anime', items: timedAnime.slice(0, ROW_LIMIT) },
  ];
  const stats = { movieGroups: movies.length, timedMovies: timedMovies.length, series: shows.length, timedSeries: timedShows.length, animeSeries: shows.filter((x) => x.anime).length, timedAnime: timedAnime.length,
    dualMovies: dualOf.size, dualMoviesBoth: [...dualOf.values()].filter((v) => v['1080p'] && v['720p']).length, dualSeries: shows.filter((x) => x.dual).length, dualAnime: shows.filter((x) => x.dual && x.anime).length,
    dualPreferred: [...m.groups.values()].filter((g) => ['1080p', '720p'].some((r) => g.bestDual[r] && g.best[r] !== g.bestDual[r])).length,
    seriesDroppedForDual: pref.dropped, dualDirs: dualDirCount, libraryTitles, uhdMovies: m.uhd.size, ...m.counts };
  const sig = JSON.stringify(rows);
  if (sig === lastSig) return { changed: false, stats };
  lastSig = sig;
  writeAtomic(HOME_FILE, JSON.stringify({ version: 1, gatewayUrl: GATEWAY_URL, generatedAt: Date.now(), tsvMtime: m.mtime, stats, rows }));
  return { changed: true, stats };
}

// ---- main loop --------------------------------------------------------------
let model = null;
async function pass() {
  let st;
  try { st = fs.statSync(TSV_PATH); } catch { return { retry: true, info: { error: 'no index yet' } }; }
  let indexing = false, tsvGateway = '';
  try {
    const tm = JSON.parse(fs.readFileSync(TSV_META, 'utf8'));
    indexing = tm.status === 'Updating';
    tsvGateway = String(tm.gatewayUrl || '');
  } catch {}
  // the index on disk is still the previous gateway's (the indexer is rebuilding it): never mix the two
  if (tsvGateway && tsvGateway !== GATEWAY_URL) return { retry: true, info: { error: 'index belongs to another gateway' } };
  const t0 = Date.now();
  if (!model || model.mtime !== st.mtimeMs) model = await buildModel(st.mtimeMs);
  const t1 = Date.now();
  const times = await refreshTimes(model);
  const fresh = await discoverNew(model);
  saveStateNow();
  const out = writeHome(model);
  const info = { at: new Date().toISOString(), indexing, modelMs: t1 - t0, scanMs: Date.now() - t1, ...times, ...fresh, changed: out.changed, stats: out.stats, rssMB: Math.round(process.memoryUsage().rss / 1048576) };
  try { writeAtomic(LAST_FILE, JSON.stringify(info)); } catch {}
  return { retry: indexing, info };
}

function mpvRunning() {
  return new Promise((resolve) => {
    execFile('tasklist', ['/FI', 'IMAGENAME eq mpv.exe', '/NH'], { windowsHide: true }, (err, out) => resolve(err ? true : /mpv\.exe/i.test(String(out))));
  });
}

// Waits for the next pass. After a pass on an index that was still being built, it returns 'indexed' as soon as the
// indexer has finished, instead of only after RETRY_INTERVAL: a homepage built from a partial index (for example before
// the anime server was indexed) would otherwise keep empty rows, or stay on disk when the player closes meanwhile.
function indexStatus() {
  try { return String(JSON.parse(fs.readFileSync(TSV_META, 'utf8')).status || ''); } catch { return ''; }
}
async function waitNext(r) {
  const ms = r.retry ? RETRY_INTERVAL : PASS_INTERVAL;
  const watch = !!(r.info && r.info.indexing === true);
  const t0 = Date.now();
  for (;;) {
    const left = ms - (Date.now() - t0);
    if (left <= 0) return 'timer';
    await new Promise((res) => setTimeout(res, watch ? Math.min(INDEX_POLL, left) : left));
    if (watch) { const s = indexStatus(); if (s && s !== 'Updating') return 'indexed'; }
  }
}

async function main() {
  if (!takeLock()) { if (ONCE) console.log('another builder is running'); process.exit(0); }
  process.on('exit', releaseLock);
  for (;;) {
    let r;
    try { r = await pass(); } catch (e) { r = { retry: true, info: { error: String((e && e.message) || e) } }; }
    if (ONCE) { console.log(JSON.stringify(r.info)); break; }
    // the pass after indexing has finished always runs, even when the player has closed meanwhile
    if ((await waitNext(r)) !== 'indexed' && !(await mpvRunning())) break;
  }
  saveStateNow();
  process.exit(0);
}

main();
