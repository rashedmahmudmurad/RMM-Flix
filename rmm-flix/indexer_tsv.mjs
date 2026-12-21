// RMM Flix index helper: one background process per gateway while the player is open.
// Persistent search index per gateway in cache\indexes\<gateway-key>\ (paths: dfx_paths.mjs):
//   search_index.tsv      kind, quality, server, title, folder, url (the 6-column format every reader uses)
//   index_meta.json       status, schedule and integrity data (size + SHA-256 of the index and of its backup)
//   search_index.tsv.bak  the previous finished index; replaced only when a newer finished index is committed
// A refresh merges into the existing index: new URLs are added, title/quality of known URLs are updated and
// entries that were not seen are kept, so a failed folder or a server that is down never removes anything.
// Commit: temp file -> verify -> backup -> atomic rename (retried on a lock, never written in place) -> metadata.
// Schedule: 12 hours after the last successful refresh; paused while a video plays (playback_state.json written
// by dhakaflix.lua); exits when the player closes. A second start asks the running indexer to refresh now.
// Test hooks (environment): DFX_INDEX_INTERVAL_MS, DFX_INDEX_RETRY_MS, DFX_INDEX_SNAPSHOT_MS,
// DFX_INDEX_CONCURRENCY, DFX_INDEX_RENAME_TIMEOUT_MS, DFX_INDEX_STANDALONE=1 (ignore the player's lifetime),
// DFX_INDEX_CRASH_AT=<step> (kill the process at a step, for interruption tests). Arguments: --once, --force.
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import readline from "node:readline";
import { execFile } from "node:child_process";
import { loadConfig, indexPaths, safeDecode, decodeEntities, LEGACY_TSV, LEGACY_META, PLAYBACK_STATE } from "./dfx_paths.mjs";

const CFG = loadConfig();
const GATEWAY_URL = CFG.gatewayUrl;
const P = indexPaths(GATEWAY_URL);
const TSV_PATH = P.tsv, META_PATH = P.meta, BAK_PATH = P.bak;
const TMP_TSV = TSV_PATH + ".tmp", TMP_BAK = BAK_PATH + ".tmp", TMP_META = META_PATH + ".tmp";
const REQUEST_PATH = path.join(P.dir, "refresh.request");
const STATE_PATH = path.join(P.dir, "indexer_state.json");
const MISSING_PATH = path.join(P.dir, "missing_urls.txt");

const ARGS = process.argv.slice(2);
const ONCE = ARGS.includes("--once");
const FORCE = ARGS.includes("--force");
const envNum = (k, d) => { const v = Number(process.env[k]); return Number.isFinite(v) && v > 0 ? v : d; };
const INTERVAL_MS = envNum("DFX_INDEX_INTERVAL_MS", 12 * 60 * 60 * 1000);
const RETRY_MS = envNum("DFX_INDEX_RETRY_MS", 30 * 60 * 1000);
const SNAPSHOT_MS = envNum("DFX_INDEX_SNAPSHOT_MS", 30000);
const RENAME_TIMEOUT_MS = envNum("DFX_INDEX_RENAME_TIMEOUT_MS", 60000);
const CONC_INITIAL = envNum("DFX_INDEX_CONCURRENCY", 12);
const CONC_REFRESH = envNum("DFX_INDEX_CONCURRENCY", 4);
const STANDALONE = process.env.DFX_INDEX_STANDALONE === "1";
const CRASH_AT = String(process.env.DFX_INDEX_CRASH_AT || "");
const PLAYER_GRACE_MS = 120000;
const HEARTBEAT_STALE_MS = 90000;
const STARTED_AT = Date.now();

const log = (...a) => console.log(new Date().toISOString(), ...a);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
function fmtAge(ms) {
  ms = Math.max(0, ms);
  if (ms < 120000) return `${Math.round(ms / 1000)} s`;
  const m = Math.round(ms / 60000);
  return m < 60 ? `${m} min` : `${Math.floor(m / 60)} h ${m % 60} min`;
}
// Interruption tests only: terminate at a named step without running exit handlers (like a crash).
function crashPoint(step) {
  if (CRASH_AT !== step) return;
  log(`TEST: simulated crash at ${step}`);
  process.kill(process.pid, "SIGKILL");
}

const hostOf = (u) => { try { return new URL(u).hostname.toLowerCase(); } catch { return ""; } };
const GW_HOST = hostOf(GATEWAY_URL);
const IPV4 = /^\d{1,3}(\.\d{1,3}){3}$/;
// Media servers are discovered from the gateway's own links. Only hosts on the
// gateway's network are followed (same /24 for IP gateways, same domain otherwise),
// unless config.json lists serverHosts explicitly.
function isServerHost(h) {
  if (!h || !GW_HOST) return false;
  if (h === GW_HOST) return true;
  if (CFG.serverHosts.length) return CFG.serverHosts.includes(h);
  if (IPV4.test(GW_HOST) && IPV4.test(h)) return GW_HOST.split(".").slice(0, 3).join(".") === h.split(".").slice(0, 3).join(".");
  const dom = GW_HOST.split(".").slice(-2).join(".");
  return !IPV4.test(h) && (h === dom || h.endsWith("." + dom));
}

// Everything mpv/FFmpeg plays (VLC-like breadth). .iso stays listed for compatibility.
const MEDIA_EXTS = [
  ".mkv", ".mp4", ".avi", ".mov", ".webm", ".m4v", ".ts", ".m3u8", ".wmv", ".iso",
  ".flv", ".f4v", ".mpg", ".mpeg", ".mpe", ".m2v", ".vob", ".m2ts", ".mts", ".3gp", ".3g2", ".ogv", ".ogm", ".divx",
  ".xvid", ".asf", ".rm", ".rmvb", ".qt", ".mxf", ".wtv", ".dv", ".y4m",
  ".mp3", ".flac", ".m4a", ".aac", ".ogg", ".oga", ".opus", ".wav", ".wma", ".ac3", ".dts", ".mka", ".ape", ".wv", ".aiff",
];
const SUB_EXTS = [".srt", ".ass", ".ssa", ".vtt", ".sub"];
const IMG_EXTS = [".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp", ".avif"];

async function fetchHtml(url) {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), 5000);
  try {
    const res = await fetch(url, { signal: ctrl.signal });
    if (!res.ok) return null;
    return await res.text();
  } catch {
    return null;
  } finally {
    clearTimeout(t);
  }
}

function parseLinks(baseUrl, html) {
  const items = [];
  const seen = new Set();
  const re = /<a[^>]+href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/gi;
  let m;
  while ((m = re.exec(html)) !== null) {
    const href = m[1];
    if (href === ".." || href === "../" || href.startsWith("/_h5ai") || href.startsWith("?") || href.startsWith("#")) continue;
    let full;
    try { full = new URL(href, baseUrl).toString(); } catch { continue; }
    if (!isServerHost(hostOf(full)) || seen.has(full)) continue;
    seen.add(full);
    const title = decodeEntities(m[2].replace(/<[^>]+>/g, "")).replace(/[\t\r\n]+/g, " ").replace(/\s+/g, " ").trim()
      || safeDecode(full.split("/").filter(Boolean).pop() || full);
    if (title === "Parent Directory") continue;
    const lower = full.toLowerCase();
    const isDir = full.endsWith("/");
    const isMedia = !isDir && MEDIA_EXTS.some((e) => lower.endsWith(e));
    const isSub = !isDir && SUB_EXTS.some((e) => lower.endsWith(e));
    const isImg = !isDir && IMG_EXTS.some((e) => lower.endsWith(e));
    if (isDir || isMedia || isSub || isImg) {
      let quality = "";
      if (/2160p|4k/i.test(title) || /2160p|4k/i.test(full)) quality = "4K";
      else if (/1080p/i.test(title) || /1080p/i.test(full)) quality = "1080p";
      else if (/720p/i.test(title) || /720p/i.test(full)) quality = "720p";
      const kind = isDir ? "D" : (isMedia ? "V" : (isSub ? "S" : "I"));
      items.push({ kind, title, url: full, isDir, quality });
    }
  }
  return items;
}

// ---- files -----------------------------------------------------------------------------------------------
function tryUnlink(f) { try { fs.unlinkSync(f); return true; } catch { return false; } }
function readJson(f) { try { return JSON.parse(fs.readFileSync(f, "utf8").replace(/^\uFEFF/, "")); } catch { return null; } }
function stamp() { return new Date().toISOString().replace(/[-:]/g, "").replace(/\..*$/, ""); }
// An index file that cannot be used is never deleted: it is kept under a new name.
function setAside(f, why) {
  if (!fs.existsSync(f)) return;
  let to = `${f}.${why}-${stamp()}`;
  for (let i = 2; fs.existsSync(to); i++) to = `${f}.${why}-${stamp()}-${i}`; // never replaces an earlier one
  try { fs.renameSync(f, to); log(`kept ${path.basename(f)} as ${path.basename(to)} (not deleted)`); }
  catch (e) { log(`could not keep ${path.basename(f)} aside: ${e.code || e.message}`); }
}
// Atomic replace. A target held open by a reader (EPERM/EACCES/EBUSY) is retried with backoff. There is no
// fallback to writing in place: after RENAME_TIMEOUT_MS the commit is abandoned and the old file stays.
async function renameRetry(src, dst) {
  const t0 = Date.now();
  let delay = 50, tries = 0;
  for (;;) {
    try {
      fs.renameSync(src, dst);
      if (tries) log(`${path.basename(dst)}: replaced after ${tries} retries (${fmtAge(Date.now() - t0)})`);
      return;
    } catch (e) {
      if (!["EPERM", "EACCES", "EBUSY"].includes(e.code) || Date.now() - t0 >= RENAME_TIMEOUT_MS) throw e;
      if (!tries) log(`${path.basename(dst)} is locked (${e.code}): retrying`);
      tries++;
      await sleep(delay);
      delay = Math.min(delay * 2, 2000);
    }
  }
}
// size, SHA-256 and line count of a file (null when unreadable)
function fileDigest(file) {
  return new Promise((resolve) => {
    const h = crypto.createHash("sha256");
    let size = 0, nl = 0, last = -1;
    const s = fs.createReadStream(file, { highWaterMark: 1 << 20 });
    s.on("data", (b) => {
      h.update(b);
      size += b.length;
      for (let i = b.indexOf(10); i !== -1; i = b.indexOf(10, i + 1)) nl++;
      last = b[b.length - 1];
    });
    s.on("error", () => resolve(null));
    s.on("end", () => resolve({ size, sha256: h.digest("hex"), lines: size === 0 ? 0 : nl + (last === 10 ? 0 : 1) }));
  });
}
// Writes the index lines (no trailing newline, as before) and returns the digest of what was written.
function writeTsvFile(map, file) {
  const fd = fs.openSync(file, "w");
  const h = crypto.createHash("sha256");
  let size = 0, n = 0, parts = [], len = 0;
  const flush = () => {
    if (!parts.length) return;
    const b = Buffer.from(parts.join(""), "utf8");
    let off = 0;
    while (off < b.length) off += fs.writeSync(fd, b, off, b.length - off);
    h.update(b);
    size += b.length;
    parts = [];
    len = 0;
  };
  try {
    for (const line of map.values()) {
      parts.push(n === 0 ? line : "\n" + line);
      len += line.length + 1;
      n++;
      if (len >= 1 << 20) flush();
    }
    flush();
    fs.fsyncSync(fd);
  } finally {
    fs.closeSync(fd);
  }
  return { size, sha256: h.digest("hex"), lines: n };
}
// url -> line. Lines without 6 columns are kept unchanged; a duplicate URL keeps its first line.
async function loadTsv(file) {
  const map = new Map();
  let bad = 0, dups = 0;
  if (!fs.existsSync(file)) return map;
  const rl = readline.createInterface({ input: fs.createReadStream(file, { encoding: "utf8", highWaterMark: 1 << 20 }), crlfDelay: Infinity });
  for await (const line of rl) {
    if (!line) continue;
    let tabs = 0;
    for (let i = line.indexOf("\t"); i !== -1; i = line.indexOf("\t", i + 1)) tabs++;
    const url = line.slice(line.lastIndexOf("\t") + 1);
    if (tabs !== 5 || !url) { map.set("\u0000" + bad++, line); continue; }
    if (map.has(url)) { dups++; continue; }
    map.set(url, line);
  }
  if (bad || dups) log(`index read: ${bad} lines kept as they are (not 6 columns), ${dups} duplicate URLs merged`);
  return map;
}
async function writeMetaAtomic(meta) {
  const text = JSON.stringify(meta);
  const fd = fs.openSync(TMP_META, "w");
  try { fs.writeSync(fd, text); fs.fsyncSync(fd); } finally { fs.closeSync(fd); }
  const back = readJson(TMP_META);
  if (!back || back.tsvSha256 !== meta.tsvSha256 || back.totalEntries !== meta.totalEntries) { tryUnlink(TMP_META); throw new Error("metadata did not verify"); }
  await renameRetry(TMP_META, META_PATH);
}
function writeSmall(file, text) {
  try { fs.writeFileSync(file + ".tmp", text); fs.renameSync(file + ".tmp", file); } catch {}
}
let stateObj = {};
function writeState(extra) {
  stateObj = { ...stateObj, ...extra, pid: process.pid, gatewayUrl: GATEWAY_URL, at: Date.now() };
  writeSmall(STATE_PATH, JSON.stringify(stateObj));
}
// Only called while holding the lock, so any temporary file is left over from an interrupted run.
function cleanupTmp() {
  for (const f of [TMP_TSV, TMP_BAK, TMP_META, STATE_PATH + ".tmp", MISSING_PATH + ".tmp"]) {
    if (fs.existsSync(f) && tryUnlink(f)) log(`ignored and removed the abandoned temporary file ${path.basename(f)}`);
  }
}

// ---- single instance per gateway ------------------------------------------------------------------------
function pidAlive(pid) { try { process.kill(pid, 0); return true; } catch (e) { return e.code === "EPERM"; } }
function takeLock() {
  for (let i = 0; i < 3; i++) {
    try { fs.writeFileSync(P.lock, JSON.stringify({ pid: process.pid, at: Date.now() }), { flag: "wx" }); return true; }
    catch (e) { if (e.code !== "EEXIST") throw e; }
    const old = readJson(P.lock);
    if (old && old.pid && old.pid !== process.pid && pidAlive(old.pid)) return false;
    tryUnlink(P.lock);
  }
  return false;
}
function releaseLock() { const cur = readJson(P.lock); if (cur && cur.pid === process.pid) tryUnlink(P.lock); }
function consumeRequest() { return fs.existsSync(REQUEST_PATH) && tryUnlink(REQUEST_PATH); }
// ---- player state (heartbeat written by dhakaflix.lua every few seconds) -------------------------------------
// playback_state.json: { at: <ms>, playing: <bool>, closed: <bool>, pid }. Without a fresh heartbeat (older player
// script, development runs) the indexer falls back to checking whether mpv.exe is running.
let hbCache = { t: 0, v: null };
function heartbeat() {
  if (Date.now() - hbCache.t < 1000) return hbCache.v;
  let v = hbCache.v; // a half-written file keeps the previous value
  // The player replaces the file by remove + rename (Windows rename does not overwrite), so a missing file right
  // after a fresh heartbeat keeps that heartbeat; it still goes stale on its own after HEARTBEAT_STALE_MS.
  try { v = JSON.parse(fs.readFileSync(PLAYBACK_STATE, "utf8")); } catch (e) { if (e.code === "ENOENT" && !(v && Date.now() - Number(v.at) < 15000)) v = null; }
  hbCache = { t: Date.now(), v };
  return v;
}
let mpvCheck = { t: 0, v: true };
function mpvRunning() {
  if (Date.now() - mpvCheck.t < 30000) return Promise.resolve(mpvCheck.v);
  return new Promise((resolve) => {
    execFile("tasklist", ["/FI", "IMAGENAME eq mpv.exe", "/NH"], { windowsHide: true }, (err, out) => {
      const v = err ? true : /mpv\.exe/i.test(String(out));
      mpvCheck = { t: Date.now(), v };
      resolve(v);
    });
  });
}
// "playing" | "idle" | "closed"
async function playerStatus() {
  const hb = heartbeat();
  const at = hb ? Number(hb.at) : NaN;
  const fresh = !!hb && Number.isFinite(at) && Date.now() - at < HEARTBEAT_STALE_MS;
  if (fresh && hb.closed === true) return !STANDALONE && at > STARTED_AT ? "closed" : "idle";
  if (fresh) return hb.playing === true ? "playing" : "idle";
  if (STANDALONE || Date.now() - STARTED_AT < PLAYER_GRACE_MS) return "idle";
  return (await mpvRunning()) ? "idle" : "closed";
}
let pausedSince = 0;
// Called before every folder request: waits while a video plays; false once the player has closed.
async function gate() {
  for (;;) {
    const s = await playerStatus();
    if (s === "closed") return false;
    if (s !== "playing") {
      if (pausedSince) {
        log(`playback stopped: refresh resumed (paused for ${fmtAge(Date.now() - pausedSince)})`);
        pausedSince = 0;
        writeState({ state: "scanning" });
      }
      return true;
    }
    if (!pausedSince) { pausedSince = Date.now(); log("playback active: refresh paused"); writeState({ state: "paused" }); }
    await sleep(1000);
  }
}
// Waits until the next scheduled refresh, a refresh request, or the player closing.
async function idleWait(ms) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    await sleep(Math.min(2000, Math.max(50, end - Date.now())));
    if (fs.existsSync(REQUEST_PATH)) return "request";
    if ((await playerStatus()) === "closed") return "closed";
  }
  return "timeout";
}
// "force" (refresh now) or "check" (re-evaluate the schedule); null when there is no request
function takeRequest() {
  if (!fs.existsSync(REQUEST_PATH)) return null;
  let v = "check";
  try { v = fs.readFileSync(REQUEST_PATH, "utf8").trim() === "force" ? "force" : "check"; } catch {}
  tryUnlink(REQUEST_PATH);
  return v;
}

// ---- ownership check (indexes without a recorded gateway) ---------------------------------------------------
// Every 6-column line must name a server on this gateway's network; any foreign server means it is not ours.
async function checkOwnership(file) {
  const hosts = new Set();
  let lines = 0, bad = 0;
  try {
    const rl = readline.createInterface({ input: fs.createReadStream(file, { encoding: "utf8", highWaterMark: 1 << 20 }), crlfDelay: Infinity });
    for await (const line of rl) {
      if (!line) continue;
      lines++;
      const f = line.split("\t");
      if (f.length !== 6) { bad++; continue; }
      hosts.add(f[2].toLowerCase());
    }
  } catch (e) {
    return { ok: false, why: `it could not be read (${e.code || e.message})` };
  }
  const foreign = [...hosts].filter((h) => !isServerHost(h));
  const ok = lines > 0 && hosts.size > 0 && foreign.length === 0;
  const why = ok
    ? `all ${lines} entries are on this gateway's servers (${[...hosts].sort().join(", ")})${bad ? `; ${bad} malformed lines` : ""}`
    : (foreign.length ? `servers ${foreign.slice(0, 5).join(", ")} are not on this gateway's network` : "it is empty");
  return { ok, why, lines };
}

// ---- migration of the 0.1.0 index (cache\search_index.tsv + cache\index_meta.json) ---------------------------
// Copied into the gateway folder, verified (size + SHA-256), and only then are the old files removed.
// It is never assigned to a gateway it cannot be shown to belong to; in that case it is left untouched.
async function migrateLegacy() {
  if (!fs.existsSync(LEGACY_TSV)) return;
  if (fs.existsSync(META_PATH) || fs.existsSync(TSV_PATH)) {
    // finish a migration that was interrupted after its verified copy was committed: the old file is removed only
    // when it is byte-identical to the migrated source and the gateway's own index verifies
    const cm = readJson(META_PATH);
    if (cm && cm.gatewayUrl === GATEWAY_URL && cm.migratedFrom && cm.migratedFrom.sha256) {
      const ld = await fileDigest(LEGACY_TSV), td = await fileDigest(TSV_PATH);
      if (ld && ld.sha256 === cm.migratedFrom.sha256 && td && td.sha256 === cm.tsvSha256 && td.size === cm.tsvBytes) {
        tryUnlink(LEGACY_TSV);
        tryUnlink(LEGACY_META);
        log("migration: finished an interrupted migration (the old index was identical to the verified migrated copy)");
        return;
      }
    }
    log("migration: this gateway already has its own index; the old cache\\search_index.tsv is left untouched");
    return;
  }
  const lm = readJson(LEGACY_META);
  let ok, why;
  if (lm && typeof lm.gatewayUrl === "string" && lm.gatewayUrl.trim()) {
    let g = lm.gatewayUrl.trim();
    if (!g.endsWith("/")) g += "/";
    ok = g === GATEWAY_URL;
    why = ok ? "its metadata names this gateway" : `its metadata names another gateway (${g})`;
  } else {
    ({ ok, why } = await checkOwnership(LEGACY_TSV));
  }
  if (!ok) { log(`migration: the old index was not migrated: ${why}. It is left untouched.`); return; }
  log(`migration: the old index belongs to ${GATEWAY_URL}: ${why}`);
  const src = await fileDigest(LEGACY_TSV);
  if (!src) { log("migration: the old index could not be read; left untouched"); return; }
  fs.copyFileSync(LEGACY_TSV, TMP_TSV);
  const cp = await fileDigest(TMP_TSV);
  if (!cp || cp.sha256 !== src.sha256 || cp.size !== src.size) { tryUnlink(TMP_TSV); log("migration: the copy did not verify; the old index is left untouched"); return; }
  crashPoint("migrate-copied");
  await renameRetry(TMP_TSV, TSV_PATH);
  const m0 = lm || {};
  const finished = m0.status === "Complete" || m0.status === "Partial";
  const meta = {
    formatVersion: 2, gatewayUrl: GATEWAY_URL, gatewayKey: P.key,
    updatedAt: Number(m0.updatedAt) || Date.now(), updatedText: m0.updatedText || new Date().toLocaleString(),
    status: finished ? m0.status : "Partial", complete: m0.status === "Complete",
    failedPaths: Array.isArray(m0.failedPaths) ? m0.failedPaths : [], failedServers: Array.isArray(m0.failedServers) ? m0.failedServers : [],
    dirsScanned: Number(m0.dirsScanned) || 0, dirsQueued: Number(m0.dirsQueued) || 0,
    // the 6-hour schedule continues from the old index's last finished scan
    lastSuccessAt: finished && Number(m0.totalEntries) === cp.lines ? (Number(m0.updatedAt) || null) : null,
    lastAttemptAt: Number(m0.updatedAt) || null, lastFailedAt: null,
    totalEntries: cp.lines, tsvBytes: cp.size, tsvSha256: cp.sha256, backup: null,
    migratedFrom: { file: "cache\\search_index.tsv (0.1.0)", at: Date.now(), legacyStatus: m0.status || null, legacyEntries: Number(m0.totalEntries) || null, sha256: src.sha256, ownership: why },
  };
  await writeMetaAtomic(meta);
  crashPoint("migrate-meta");
  const chk = await fileDigest(TSV_PATH);
  const mm = readJson(META_PATH);
  if (!chk || chk.sha256 !== src.sha256 || !mm || mm.tsvSha256 !== src.sha256) { log("migration: verification after the move failed; the old index is kept"); return; }
  tryUnlink(LEGACY_TSV);
  tryUnlink(LEGACY_META);
  log(`migration: done (${cp.lines} entries, ${cp.size} bytes, sha256 ${src.sha256.slice(0, 16)}...); the old files were removed after verification`);
}

// ---- startup verification and backup recovery ---------------------------------------------------------
async function adoptUnverified(meta, d, why) {
  const m = {
    ...(meta || {}), formatVersion: 2, gatewayUrl: GATEWAY_URL, gatewayKey: P.key,
    updatedAt: Date.now(), updatedText: new Date().toLocaleString(), status: "Partial", complete: false,
    failedPaths: [], failedServers: [], lastSuccessAt: null, lastAttemptAt: (meta && meta.lastAttemptAt) || null, lastFailedAt: null,
    totalEntries: d.lines, tsvBytes: d.size, tsvSha256: d.sha256, backup: (meta && meta.backup) || null, adoptedAt: Date.now(), adoptedWhy: why,
  };
  await writeMetaAtomic(m);
  log(`kept the unverified index (${d.lines} entries) because ${why}; it is refreshed now`);
  return m;
}
async function validateOrRecover() {
  let meta = readJson(META_PATH);
  if (meta && meta.gatewayUrl !== GATEWAY_URL) {
    log(`this folder holds the index of ${meta.gatewayUrl}: kept aside, a new index is built for ${GATEWAY_URL}`);
    for (const f of [TSV_PATH, BAK_PATH, META_PATH]) setAside(f, "other-gateway");
    return null;
  }
  if (!meta && fs.existsSync(META_PATH)) setAside(META_PATH, "unreadable");
  const d = fs.existsSync(TSV_PATH) ? await fileDigest(TSV_PATH) : null;
  if (meta && !meta.tsvSha256 && !d) return meta; // "gateway unreachable" marker: there is no index yet
  if (meta && d && d.sha256 === meta.tsvSha256 && d.size === meta.tsvBytes) {
    log(`index verified: ${d.lines} entries, ${meta.status}, last successful refresh ${meta.lastSuccessAt ? fmtAge(Date.now() - meta.lastSuccessAt) + " ago" : "none yet"}`);
    return meta;
  }
  if (meta && meta.tsvSha256) log(`index does not match its metadata (${d ? `${d.size} bytes, expected ${meta.tsvBytes}` : "file missing"})`);
  else if (d) log("index found without matching metadata");
  // 1. the backup: either a copy of the last committed index, or the previous index recorded in the metadata
  const b = fs.existsSync(BAK_PATH) ? await fileDigest(BAK_PATH) : null;
  const asCurrent = !!(meta && b && meta.tsvSha256 && b.sha256 === meta.tsvSha256);
  const asPrevious = !!(meta && b && meta.backup && b.sha256 === meta.backup.sha256);
  if (asCurrent || asPrevious) {
    if (d) setAside(TSV_PATH, "uncommitted");
    fs.copyFileSync(BAK_PATH, TMP_TSV);
    const c = await fileDigest(TMP_TSV);
    if (!c || c.sha256 !== b.sha256) { tryUnlink(TMP_TSV); log("the recovery copy did not verify: a new index is built (the backup is kept)"); return null; }
    await renameRetry(TMP_TSV, TSV_PATH);
    const bk = meta.backup || {};
    const m = asCurrent
      ? { ...meta, recoveredAt: Date.now(), recoveredFrom: "backup (identical to the last committed index)" }
      : { ...meta, status: bk.status || "Partial", complete: bk.status === "Complete", updatedAt: bk.updatedAt || meta.updatedAt,
          updatedText: bk.updatedText || meta.updatedText, lastSuccessAt: bk.lastSuccessAt || null, totalEntries: b.lines,
          tsvBytes: b.size, tsvSha256: b.sha256, recoveredAt: Date.now(), recoveredFrom: "backup (previous index)" };
    await writeMetaAtomic(m);
    log(`recovered the index from ${path.basename(BAK_PATH)} (${b.lines} entries, ${m.recoveredFrom}); the backup is kept`);
    return m;
  }
  // 2. an index that cannot be verified but provably belongs to this gateway is kept (and merged by the next refresh)
  if (d) {
    const o = await checkOwnership(TSV_PATH);
    if (o.ok) return adoptUnverified(meta, d, o.why);
    setAside(TSV_PATH, "unverified");
  }
  if (b) setAside(BAK_PATH, "unverified");
  log("no usable index or backup: a new index is built");
  return meta && !meta.tsvSha256 ? meta : null;
}
// ---- commit ------------------------------------------------------------------------------------------------
const FINISHED = (m) => !!(m && m.tsvSha256 && (m.status === "Complete" || m.status === "Partial"));
const lastFailed = (m) => !!(m && (Number(m.lastFailedAt) || 0) > (Number(m.lastSuccessAt) || 0));
// Crash-safe commit. Order: temp file -> verify -> backup of the current finished index (copy, verify, rename)
// -> atomic rename of the new index -> metadata last. After a crash at any step the files on disk are a state
// that validateOrRecover() accepts or recovers from; the last committed index is never lost.
async function commit(map, fields, rotateBackup) {
  const cur = readJson(META_PATH);
  const w = writeTsvFile(map, TMP_TSV);
  crashPoint("tmp-written");
  const v = await fileDigest(TMP_TSV);
  if (!v || v.sha256 !== w.sha256 || v.size !== w.size || v.lines !== w.lines) { // w = what was written (the scan may keep adding to map meanwhile)
    tryUnlink(TMP_TSV);
    throw new Error(`the new index did not verify (${v ? v.lines : "unreadable"} of ${w.lines} lines)`);
  }
  let backup = (cur && cur.gatewayUrl === GATEWAY_URL && cur.backup) || null;
  if (rotateBackup && FINISHED(cur) && fs.existsSync(TSV_PATH)) {
    const cd = await fileDigest(TSV_PATH);
    if (cd && cd.sha256 === cur.tsvSha256 && cd.size === cur.tsvBytes) {
      fs.copyFileSync(TSV_PATH, TMP_BAK);
      const bd = await fileDigest(TMP_BAK);
      if (!bd || bd.sha256 !== cd.sha256) { tryUnlink(TMP_BAK); tryUnlink(TMP_TSV); throw new Error("the backup copy did not verify"); }
      await renameRetry(TMP_BAK, BAK_PATH);
      backup = { sha256: cd.sha256, bytes: cd.size, entries: cd.lines, status: cur.status, updatedAt: cur.updatedAt,
        updatedText: cur.updatedText, lastSuccessAt: cur.lastSuccessAt || null, savedAt: Date.now() };
      crashPoint("backup-rotated");
    } else {
      log("the current index does not match its metadata: the existing backup is left as it is");
    }
  }
  await renameRetry(TMP_TSV, TSV_PATH);
  crashPoint("tsv-renamed");
  const meta = { ...fields, totalEntries: w.lines, tsvBytes: w.size, tsvSha256: w.sha256, backup };
  await writeMetaAtomic(meta);
  crashPoint("meta-written");
  return meta;
}
async function noteFailure(t0, err) {
  try {
    const m = readJson(META_PATH);
    if (m && m.gatewayUrl === GATEWAY_URL) await writeMetaAtomic({ ...m, lastAttemptAt: t0, lastFailedAt: Date.now(), lastError: err });
  } catch (e) { log(`could not record the failure: ${e.message}`); }
}
async function gatewayFailed(meta, t0) {
  const keep = !!(meta && meta.tsvSha256);
  log(`gateway not reachable (${GATEWAY_URL})${keep ? ": the existing index is kept unchanged" : ""}`);
  if (keep) await noteFailure(t0, "gateway not reachable");
  else {
    // the marker the player shows as "gateway not reachable" (status Partial, no entries, the gateway in failedPaths)
    try {
      await writeMetaAtomic({ formatVersion: 2, gatewayUrl: GATEWAY_URL, gatewayKey: P.key, updatedAt: Date.now(), updatedText: new Date().toLocaleString(),
        status: "Partial", complete: false, failedPaths: [GATEWAY_URL], failedServers: [GW_HOST], dirsScanned: 0, dirsQueued: 0, totalEntries: 0,
        lastSuccessAt: null, lastAttemptAt: t0, lastFailedAt: Date.now(), lastError: "gateway not reachable" });
    } catch (e) { log(`could not record the failure: ${e.message}`); }
  }
  writeState({ state: "idle", lastResult: "gateway not reachable" });
  return { ok: false };
}

// ---- scan + merge ------------------------------------------------------------------------------------------
async function refresh(meta) {
  const t0 = Date.now();
  const initial = !FINISHED(meta);
  writeState({ state: "scanning", startedAt: t0, dirsScanned: 0 });
  let gwHtml = await fetchHtml(GATEWAY_URL);
  if (!gwHtml) gwHtml = await fetchHtml(GATEWAY_URL);
  if (!gwHtml) return gatewayFailed(meta, t0);
  const merged = meta && meta.tsvSha256 && fs.existsSync(TSV_PATH) ? await loadTsv(TSV_PATH) : new Map();
  const before = merged.size;
  log(initial ? `building the index${before ? ` (continuing from ${before} entries)` : ""}` : `refresh started: merging into ${before} entries`);

  const queue = parseLinks(GATEWAY_URL, gwHtml).filter((x) => x.isDir).map((x) => x.url);
  // folders that failed last time are retried first
  for (const fp of meta && Array.isArray(meta.failedPaths) ? meta.failedPaths : []) if (fp !== GATEWAY_URL && !queue.includes(fp)) queue.push(fp);
  const visited = new Set([GATEWAY_URL]);
  const seenUrls = new Set();
  const failedPaths = new Set(), failedServers = new Set();
  const st = { added: 0, updated: 0, unchanged: 0, duplicates: 0 };
  let dirsScanned = 0, aborted = false, done = false, snapBusy = false;
  // merge as the scan goes: new URL -> added; known URL -> title/quality (the whole line) updated; unseen -> kept
  const put = (kind, quality, server, title, folder, url) => {
    if (seenUrls.has(url)) { st.duplicates++; return; }
    seenUrls.add(url);
    const line = `${kind}\t${quality}\t${server}\t${String(title).replace(/[\t\r\n]+/g, " ")}\t${String(folder).replace(/[\t\r\n]+/g, " ")}\t${url}`;
    const old = merged.get(url);
    if (old === undefined) { merged.set(url, line); st.added++; }
    else if (old !== line) { merged.set(url, line); st.updated++; }
    else st.unchanged++;
  };
  for (const url of queue) {
    try {
      const u = new URL(url);
      const t = safeDecode(u.pathname.split("/").filter(Boolean).pop() || url);
      put("D", /1080p/i.test(url) ? "1080p" : (/720p/i.test(url) ? "720p" : ""), u.hostname, t, safeDecode(u.pathname), url);
    } catch {}
  }
  const baseFields = (status) => ({
    formatVersion: 2, gatewayUrl: GATEWAY_URL, gatewayKey: P.key, updatedAt: Date.now(), updatedText: new Date().toLocaleString(),
    status, complete: status === "Complete", failedPaths: [...failedPaths].slice(0, 200), failedServers: [...failedServers],
    dirsScanned, dirsQueued: queue.length, lastSuccessAt: null, lastAttemptAt: t0, lastFailedAt: (meta && meta.lastFailedAt) || null,
    lastError: null, missingCount: (meta && meta.missingCount) ?? null, migratedFrom: (meta && meta.migratedFrom) || undefined,
  });
  // initial build only: progress is committed every SNAPSHOT_MS so search and the homepage fill in meanwhile.
  // A refresh of a finished index commits only at the end; the previous index stays in use until then.
  const snapshot = async () => {
    if (snapBusy) return;
    snapBusy = true;
    try { await commit(merged, baseFields("Updating"), false); log(`snapshot: ${merged.size} entries, ${dirsScanned} folders`); }
    catch (e) { tryUnlink(TMP_TSV); log(`snapshot skipped: ${e.message}`); }
    finally { snapBusy = false; }
  };
  let lastSnap = t0 - SNAPSHOT_MS + Math.min(5000, SNAPSHOT_MS);
  const snapLoop = initial ? (async () => {
    while (!done) {
      await sleep(250);
      if (!done && !pausedSince && Date.now() - lastSnap >= SNAPSHOT_MS) { lastSnap = Date.now(); await snapshot(); }
    }
  })() : null;

  let idx = 0, active = 0, lastProgress = 0;
  const conc = initial ? CONC_INITIAL : CONC_REFRESH;
  async function worker() {
    for (;;) {
      if (aborted) return;
      if (idx >= queue.length) { if (active === 0) return; await sleep(25); continue; }
      const url = queue[idx++];
      if (visited.has(url)) continue;
      visited.add(url);
      active++;
      try {
        if (!(await gate())) { aborted = true; return; }
        dirsScanned++;
        let html = await fetchHtml(url);
        if (!html) html = await fetchHtml(url); // retry once before marking it failed
        if (!html) { failedPaths.add(url); failedServers.add(hostOf(url)); continue; }
        for (const ch of parseLinks(url, html)) {
          try { const u = new URL(ch.url); put(ch.kind, ch.quality, u.hostname, ch.title, safeDecode(u.pathname), ch.url); } catch {}
          if (ch.isDir && !visited.has(ch.url)) queue.push(ch.url);
        }
      } finally {
        active--;
      }
      if (Date.now() - lastProgress > 5000) {
        lastProgress = Date.now();
        writeState({ state: pausedSince ? "paused" : "scanning", startedAt: t0, dirsScanned, queued: queue.length, entries: merged.size, ...st });
      }
    }
  }
  await Promise.all(Array.from({ length: conc }, worker));
  done = true;
  if (snapLoop) await snapLoop;
  while (snapBusy) await sleep(50);

  if (aborted) {
    log(`player closed during the ${initial ? "initial scan" : "refresh"} (${dirsScanned} folders scanned)`);
    if (initial && merged.size > before) {
      try { await commit(merged, baseFields("Updating"), false); log(`progress kept: ${merged.size} entries; the scan continues on the next start`); }
      catch (e) { tryUnlink(TMP_TSV); log(`progress not saved: ${e.message}`); }
    } else log("the committed index is unchanged");
    writeState({ state: "stopped", aborted: true });
    return { ok: false, closed: true };
  }
  if (merged.size < before) throw new Error("internal error: the merge would shrink the index");
  const status = failedPaths.size === 0 ? "Complete" : "Partial";
  // URLs not seen in a complete scan are kept (never removed) and listed in missing_urls.txt for a later clean-up
  let missing = null;
  if (status === "Complete") { missing = []; for (const k of merged.keys()) if (k.charCodeAt(0) !== 0 && !seenUrls.has(k)) missing.push(k); }
  const now = Date.now();
  const stats = { ...st, notSeenKept: missing ? missing.length : null, before, after: merged.size, failedFolders: failedPaths.size, dirsScanned, ms: now - t0 };
  const fields = { ...baseFields(status), lastSuccessAt: now, missingCount: missing ? missing.length : ((meta && meta.missingCount) ?? null), lastRefresh: stats };
  try { await commit(merged, fields, !initial); }
  catch (e) {
    tryUnlink(TMP_TSV); tryUnlink(TMP_BAK);
    log(`the scan finished but the commit failed: ${e.message}. The previous index is kept.`);
    await noteFailure(t0, `commit failed: ${e.message}`);
    writeState({ state: "idle", lastResult: "commit failed" });
    return { ok: false };
  }
  if (missing) writeSmall(MISSING_PATH, missing.join("\n"));
  log(`refresh ${status}: ${merged.size} entries (+${st.added} new, ${st.updated} updated, ${st.unchanged} unchanged, ${missing ? missing.length : "n/a"} not seen and kept, ${st.duplicates} duplicate links ignored); ${failedPaths.size} failed folders; ${dirsScanned} folders in ${fmtAge(now - t0)}`);
  writeState({ state: "idle", lastResult: status, ...stats });
  return { ok: true };
}

// ---- schedule ------------------------------------------------------------------------------------------
// Due 6 hours (INTERVAL_MS) after the last successful refresh; after a failure (gateway down, commit failed)
// retried RETRY_MS after that failure. A restart within the interval does not scan.
function dueAt(meta) {
  if (!meta) return 0;
  const ls = Number(meta.lastSuccessAt) || 0, lf = Number(meta.lastFailedAt) || 0;
  if (!ls) return lf ? lf + RETRY_MS : 0;
  let due = ls + INTERVAL_MS;
  if (lf > ls) due = Math.max(due, lf + RETRY_MS);
  return due;
}
async function main() {
  if (!GATEWAY_URL) { log("no gateway configured: nothing to index"); return 0; }
  fs.mkdirSync(P.dir, { recursive: true });
  if (!takeLock()) {
    writeSmall(REQUEST_PATH, FORCE ? "force" : "check");
    log(`an indexer is already running for ${GATEWAY_URL}: asked it to ${FORCE ? "refresh now" : "check its schedule"}`);
    return 0;
  }
  process.on("exit", releaseLock);
  for (const sig of ["SIGINT", "SIGTERM", "SIGBREAK", "SIGHUP"]) { try { process.on(sig, () => process.exit(0)); } catch {} }
  log(`indexer ${process.pid} for ${GATEWAY_URL} in ${P.dir} (refresh ${fmtAge(INTERVAL_MS)} after the last successful refresh)`);
  cleanupTmp();
  await migrateLegacy();
  let meta = await validateOrRecover();
  const req0 = takeRequest();
  let forceNext = FORCE || req0 === "force" || (req0 === "check" && lastFailed(meta));
  let notBefore = 0;
  for (;;) {
    const now = Date.now();
    const due = forceNext ? now : Math.max(dueAt(meta), notBefore);
    if (now >= due) {
      forceNext = false;
      if (!(await gate())) { log("player closed: exiting"); break; }
      let r;
      try { r = await refresh(meta); }
      catch (e) { tryUnlink(TMP_TSV); tryUnlink(TMP_BAK); log(`refresh failed: ${e.message}`); r = { ok: false }; }
      meta = readJson(META_PATH) || meta;
      if (!r.ok) notBefore = Date.now() + RETRY_MS;
      if (r.closed || ONCE) break;
      continue;
    }
    const ls = meta && Number(meta.lastSuccessAt);
    log(`next refresh in ${fmtAge(due - now)}${ls ? ` (last successful refresh ${fmtAge(now - ls)} ago)` : ""}`);
    writeState({ state: "waiting", nextAt: due });
    if (ONCE) break;
    const w = await idleWait(due - now);
    if (w === "closed") { log("player closed: exiting"); break; }
    if (w === "request") {
      const q = takeRequest();
      if (q === "force" || (q === "check" && lastFailed(meta))) { forceNext = true; log(`refresh requested (${q})`); }
    }
  }
  writeState({ state: "stopped" });
  return 0;
}
main().then((c) => process.exit(c), (e) => { log(`fatal: ${(e && e.stack) || e}`); process.exit(1); });
