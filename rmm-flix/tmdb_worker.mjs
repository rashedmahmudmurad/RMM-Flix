import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import crypto from "node:crypto";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { pickPoster } from "./poster_pick.mjs";
import { GatewayBrowser } from "./browse.mjs";
import { DownloadManager, probeUrl, pickDownloadFolder } from "./downloads.mjs";
import { writeClipboard } from "./clipboard.mjs";
import { exactRasters } from "./pixel_raster.mjs";
import { DATA_DIR, CACHE_DIR, PACKAGED, TEST_GUARD, PLAYBACK_STATE, CONFIG_PATH, loadConfig, indexPaths, safeDecode, decodeEntities } from "./dfx_paths.mjs";

const execFileAsync = promisify(execFile);
const CFG = loadConfig();
const browseFixture = TEST_GUARD && /^http:\/\/127\.0\.0\.1:/.test(CFG.gatewayUrl);
const gatewayBrowser = new GatewayBrowser(browseFixture
  ? { portal: new URL('index.html', CFG.gatewayUrl).href, roots: [CFG.gatewayUrl], fixture: true } : {});
let downloads;
// Warm discovery at startup, without delaying worker readiness or playback.
gatewayBrowser.categories().catch(e => console.warn('browse discovery:', e.message));

const PORT = Number(process.env.DFX_PORT) || 47821;
const HOST = "127.0.0.1";
const GATEWAY_ORIGIN = CFG.gatewayUrl;
// ---- TMDB request policy (docs/TMDB_REQUEST_POLICY.md) ----
// TMDB is asked only about titles shown on the homepage, results of a search the user typed and the details of a
// title the user opened. The player marks every /resolve call with its context ("home" or "search"; anything else is
// "cache"): cache-context items, e.g. folder browsing, never reach TMDB. Indexing, index refresh, homepage building
// and playback have no TMDB code path, and background refreshes wait while a video plays.
// Test hooks, honoured only with DFX_TEST_GUARD=1 (the launcher clears them): DFX_TMDB_API / DFX_TMDB_IMG (a local
// fake TMDB), DFX_TMDB_BUDGET, DFX_TMDB_BG_MAX, DFX_TMDB_CB_MS.
const testNum = (k) => (TEST_GUARD && Number(process.env[k])) || 0;
const TMDB_API = (TEST_GUARD && process.env.DFX_TMDB_API) || "https://api.themoviedb.org/3";
const TMDB_IMG = (TEST_GUARD && process.env.DFX_TMDB_IMG) || "https://image.tmdb.org/t/p";
const SEARCH_BUDGET = testNum("DFX_TMDB_BUDGET") || 400; // new title searches per hour (manual refreshes included)
const SEARCH_WINDOW = 3600 * 1000;
const MAX_TMDB_ITEMS = 60; // items of one /resolve call that may be looked up; the rest are answered from the cache
const BG_SESSION_MAX = testNum("DFX_TMDB_BG_MAX") || 150; // background refreshes/re-checks per player session
const FORCE_COOLDOWN = 10 * 60 * 1000; // Ctrl+R: one forced TMDB refresh per title per 10 minutes
const FORCE_PER_HOUR = 120; // and at most 120 forced titles per hour
const newStats = () => ({
  api: 0, byKind: {}, byStatus: {}, images: 0, imagesSkipped: 0, http429: 0, failed: 0, skippedPaused: 0,
  skippedBudget: 0, searches: 0, cacheOnlyAnswers: 0, playbackDeferrals: 0, forceLimited: 0, bgQueued: 0, bgCapped: 0,
  breakerTrips: 0,
});
const tstats = newStats();
// The launcher puts the bundled mpv folder on PATH; DFX_MPV_COM overrides.
const MPV_COM = process.env.DFX_MPV_COM || "mpv.com";
const IMAGE_PROBE_EXE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'img2bgra.exe');

const LOCAL_APP = process.env.LOCALAPPDATA || path.join(os.tmpdir(), "RMMFlix");
const CACHE_ROOT = process.env.DFX_CACHE_ROOT || path.join(DATA_DIR, "tmdb_cache");
const POSTERS_DIR = path.join(CACHE_ROOT, "posters");
const BGRA_DIR = path.join(CACHE_ROOT, "bgra");
const META_FILE = path.join(CACHE_ROOT, "metadata.json");
const GENRE_FILE = path.join(CACHE_ROOT, "genres.json");
const TSV_PATH = indexPaths(CFG.gatewayUrl).tsv; // this gateway's index (cache\indexes\<gateway-key>\, see dfx_paths.mjs)
// Legacy development credential file; never read by packaged builds.
// (in the folder of the product name, else in that of the previous name)
const ENV_PATH = ["RMMFlix", "OrbitPlayer", "SamOnlineMPV"].map((d) => path.join(process.env.APPDATA || "", d, "tmdb.env")).find((f) => fs.existsSync(f)) || "";

fs.mkdirSync(POSTERS_DIR, { recursive: true });
fs.mkdirSync(BGRA_DIR, { recursive: true });

function loadEnv() {
  const out = { apiKey: CFG.tmdbApiKey, readToken: CFG.tmdbReadToken };
  if (out.apiKey || out.readToken || PACKAGED) return out;
  try {
    if (!fs.existsSync(ENV_PATH)) return out;
    const lines = fs.readFileSync(ENV_PATH, "utf8").split(/\r?\n/);
    for (const line of lines) {
      const m = line.match(/^\s*([A-Za-z0-9_]+)\s*=\s*(.*)\s*$/);
      if (!m) continue;
      const k = m[1];
      const v = m[2].trim().replace(/^["']|["']$/g, "");
      if (k === "TMDB_API_KEY") out.apiKey = v;
      if (k === "TMDB_READ_ACCESS_TOKEN") out.readToken = v;
    }
  } catch {}
  return out;
}

const creds = CFG.tmdbEnabled ? loadEnv() : { apiKey: "", readToken: "" };
// where the credentials come from (never their values): "user config", "built-in (launcher)", "environment" or "none"
const CRED_SOURCE = (() => {
  if (!creds.readToken && !creds.apiKey) return "none";
  try {
    const c = JSON.parse(fs.readFileSync(CONFIG_PATH, "utf8").replace(/^\uFEFF/, "")) || {};
    if (Object.keys(c).some((k) => /^tmdb/i.test(k) && String(c[k] || "").trim())) return "user config";
  } catch {}
  return PACKAGED ? "built-in (launcher)" : "environment";
})();

let metaCache = {};
try {
  if (fs.existsSync(META_FILE)) {
    metaCache = JSON.parse(fs.readFileSync(META_FILE, "utf8")) || {};
  }
} catch {
  metaCache = {};
}

let genreCache = { movie: {}, tv: {} };
try {
  if (fs.existsSync(GENRE_FILE)) {
    genreCache = JSON.parse(fs.readFileSync(GENRE_FILE, "utf8")) || { movie: {}, tv: {} };
  }
} catch {
  genreCache = { movie: {}, tv: {} };
}

let metaDirty = false;
let saveTimer = null;
function scheduleSaveMeta() {
  metaDirty = true;
  if (saveTimer) return;
  saveTimer = setTimeout(() => {
    saveTimer = null;
    if (!metaDirty) return;
    metaDirty = false;
    try {
      fs.writeFileSync(META_FILE + ".tmp", JSON.stringify(metaCache));
      fs.renameSync(META_FILE + ".tmp", META_FILE);
    } catch {}
  }, 800);
}

let folderImagesMap = new Map();
let lastTsvMtime = 0;
function loadFolderImagesFromTsv() {
  try {
    if (!fs.existsSync(TSV_PATH)) return;
    const st = fs.statSync(TSV_PATH);
    if (st.mtimeMs === lastTsvMtime && folderImagesMap.size > 0) return;
    lastTsvMtime = st.mtimeMs;
    const map = new Map();
    const text = fs.readFileSync(TSV_PATH, "utf8");
    for (const line of text.split("\n")) {
      if (!line.startsWith("I\t")) continue;
      const parts = line.split("\t");
      if (parts.length < 6) continue;
      const title = parts[3];
      const url = parts[5].trim();
      const slash = url.lastIndexOf("/");
      if (slash <= 0) continue;
      const folderUrl = url.slice(0, slash + 1);
      if (!map.has(folderUrl)) map.set(folderUrl, []);
      map.get(folderUrl).push({ title, url });
    }
    folderImagesMap = map;
  } catch {}
}

function hashKey(s) {
  return crypto.createHash("sha1").update(String(s)).digest("hex").slice(0, 20);
}

let lastTmdbRequestAt = 0;
// HTTP 429: no API request is sent before backoffUntil (Retry-After when given, else 2, 4, 8 ... s; at most 5 min).
let backoffUntil = 0;
let backoffLevel = 0;
const backoffLeft = () => Math.max(0, backoffUntil - Date.now());
// Global circuit breaker: 5 failures in a row (network error, timeout, HTTP 5xx or 429) pause EVERY TMDB request,
// manual refreshes included, for 1 min, then 2, 4 ... 30 min. After a pause one probe request goes out; it closes
// the breaker on success and re-opens it on failure. HTTP 401 (credentials rejected) pauses for 30 min at once.
const CB_THRESHOLD = 5;
const CB_BASE = testNum("DFX_TMDB_CB_MS") || 60000;
const CB_MAX = 30 * 60 * 1000;
let cbFails = 0;
let cbLevel = 0;
let cbOpenUntil = 0;
let cbProbe = false;
const breakerLeft = () => Math.max(0, cbOpenUntil - Date.now());
const pausedLeft = () => Math.max(backoffLeft(), breakerLeft());
function cbFailure(auth) {
  cbFails++;
  if (!auth && cbFails < CB_THRESHOLD && cbLevel === 0) return;
  cbLevel = Math.min(cbLevel + 1, 6);
  const ms = auth ? CB_MAX : Math.min(CB_MAX, CB_BASE * 2 ** (cbLevel - 1));
  cbOpenUntil = Date.now() + ms;
  cbFails = 0;
  tstats.breakerTrips++;
  console.error(`tmdb: ${auth ? "credentials rejected" : "repeated failures"}; all TMDB requests paused for ${Math.round(ms / 1000)} s`);
}
function cbSuccess() {
  cbFails = 0;
  cbLevel = 0;
}
async function tmdbFetchJson(endpoint, meta = {}) {
  meta.status = 0;
  if (!CFG.tmdbEnabled || (!creds.readToken && !creds.apiKey)) return null;
  const kind = meta.kind || endpoint.split(/[/?]/)[1] || "other";
  const skip = () => { meta.paused = true; tstats.skippedPaused++; return null; };
  if (pausedLeft() > 0 || (cbLevel > 0 && cbProbe)) return skip();
  // Reserve a 120 ms slot so concurrent callers cannot burst past the spacing.
  const now = Date.now();
  const slot = Math.max(now, lastTmdbRequestAt + 120);
  lastTmdbRequestAt = slot;
  if (slot > now) await new Promise((r) => setTimeout(r, slot - now));
  if (pausedLeft() > 0 || (cbLevel > 0 && cbProbe)) return skip();
  const probe = cbLevel > 0;
  if (probe) cbProbe = true;

  const urlObj = new URL(TMDB_API + endpoint);
  const headers = { Accept: "application/json" };
  if (creds.readToken) {
    headers.Authorization = `Bearer ${creds.readToken}`;
  } else if (creds.apiKey) {
    urlObj.searchParams.set("api_key", creds.apiKey);
  }
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), 5000);
  try {
    tstats.api++;
    tstats.byKind[kind] = (tstats.byKind[kind] || 0) + 1;
    const res = await fetch(urlObj.toString(), { headers, signal: ctrl.signal });
    meta.status = res.status;
    tstats.byStatus[res.status] = (tstats.byStatus[res.status] || 0) + 1;
    if (res.status === 429) {
      tstats.http429++;
      backoffLevel = Math.min(backoffLevel + 1, 8);
      const ra = Number(res.headers.get("retry-after"));
      const wait = Math.min(300000, Math.max(ra > 0 ? ra * 1000 : 0, 1000 * 2 ** backoffLevel));
      backoffUntil = Math.max(backoffUntil, Date.now() + wait);
      meta.paused = true;
      cbFailure(false);
      return null;
    }
    if (res.status === 401) { tstats.failed++; cbFailure(true); return null; }
    if (res.status >= 500) { tstats.failed++; cbFailure(false); return null; }
    backoffLevel = 0;
    cbSuccess(); // any other answer (404 included) means TMDB is reachable
    if (!res.ok) { tstats.failed++; return null; }
    return await res.json();
  } catch {
    tstats.failed++;
    tstats.byStatus.network = (tstats.byStatus.network || 0) + 1;
    cbFailure(false);
    return null;
  } finally {
    clearTimeout(t);
    if (probe) cbProbe = false;
  }
}

let genresLoaded = false;
let genresRetryAt = 0;
let genresJob = null;
// Genre names (card labels) are fetched with the first title search, never at start-up; concurrent searches share
// one request pair, and a failure is retried after 10 minutes instead of on every search.
function ensureGenres() {
  if (genresLoaded) return Promise.resolve();
  if (Object.keys(genreCache.movie || {}).length > 0 && Object.keys(genreCache.tv || {}).length > 0) {
    genresLoaded = true;
    return Promise.resolve();
  }
  if (Date.now() < genresRetryAt) return Promise.resolve();
  if (genresJob) return genresJob;
  genresJob = (async () => {
    const [gm, gt] = await Promise.all([
      tmdbFetchJson("/genre/movie/list?language=en-US", { kind: "genre" }),
      tmdbFetchJson("/genre/tv/list?language=en-US", { kind: "genre" }),
    ]);
    if (!(gm && Array.isArray(gm.genres) && gt && Array.isArray(gt.genres))) {
      genresRetryAt = Date.now() + 10 * 60 * 1000;
      return;
    }
    genreCache = { movie: {}, tv: {} };
    for (const g of gm.genres) genreCache.movie[String(g.id)] = g.name;
    for (const g of gt.genres) genreCache.tv[String(g.id)] = g.name;
    genresLoaded = true;
    try {
      fs.writeFileSync(GENRE_FILE, JSON.stringify(genreCache));
    } catch {}
  })().finally(() => { genresJob = null; });
  return genresJob;
}

const NAV_DIR_RE = /^(english movies|hindi movies|south indian movies|south movies|hindi dubbed|south-movie(?:\s+hindi\s+dubbed)?|kolkata bangla|kolkata bangla movies|animation movies|foreign language|foreign language movies|imdb top(?:-250)?(?: movies)?|3d movies|tv\s*&\s*web\s*series|tv-web-series|korean tv(?:\s*&\s*web\s*series)?|anime(?:\s*&\s*cartoon\s*tv\s*series)?|cartoon(?:\s*tv\s*series)?|documentary|wwe\s*&\s*aew\s*wrestling|awards?\s*&\s*tv\s*shows|software|games|pc games|android games|console games|tutorial|dhaka-flix(?:-\d+)?|season\s*\d+|s\d{1,2}|\(?\d{4}\)?|\(?\d{4}\s*[-–]\s*\d{4}\)?|\(?\d{4}\)?\s*&\s*before|.*★.*|.*♥.*|.*♦.*)$/i;

function cleanSegmentTitle(raw) {
  let s = safeDecode(String(raw || ""))
    .replace(/\.[a-z0-9]{2,4}$/i, "")
    .replace(/~?\s*downloaded\s+from\s+.*$/i, "")
    .replace(/^\d{1,3}\.\s+/, "")
    .replace(/[\[\(\{][^\]\)\}]*?(1080p|720p|480p|2160p|4k|bluray|bdrip|brrip|webrip|web-dl|hdrip|dvdrip|x264|x265|hevc|10bit|dual audio|hindi|english|subbed|dubbed|3d|imax|extended|unrated|remastered|psa|yts|mkvcage|judas)[^\]\)\}]*[\]\)\}]/gi, " ")
    .replace(/\((TV\s+(?:Mini\s+)?Series|TV\s+Documentary|TV\s+Special|TV\s+Movie)\s*(\d{4})?[^\)]*\)/gi, " $2 ")
    .replace(/\b(S\d{1,2}E\d{1,3}|S\d{1,2}|Season\s*\d+|Episode\s*\d+|E\d{1,3})\b.*$/i, " ")
    .replace(/\b(1080p|720p|480p|2160p|4k|uhd|bluray|blu-ray|bdrip|brrip|webrip|web-dl|webdl|hdrip|dvdrip|hdtv|x264|x265|h\.?264|h\.?265|hevc|avc|10bit|8bit|aac|ac3|dts|ddp5\.?1|6ch|2ch|imax|extended|unrated|remastered|dual\s*audio|mkvcage(\.ws)?|yts(\.\w+)?|yify|rarbg|olamovies(\.\w+)?|psa(rips)?|ettv|eztv|hc|esub|proper|repack)\b/gi, " ")
    .replace(/[\._]+/g, " ")
    .replace(/\s*-\s*$/g, " ")
    .replace(/\s+/g, " ")
    .trim();

  let year = null;
  const leadYm = s.match(/^\((19\d{2}|20[0-2]\d)\)\s+(.+)$/);
  if (leadYm) {
    year = Number(leadYm[1]);
    s = leadYm[2].trim();
  } else {
    const leadMulti = s.match(/^\([^)]*(?:19\d{2}|20[0-2]\d)[^)]*\)\s+(.+)$/);
    if (leadMulti) s = leadMulti[1].trim();
  }
  const ym = s.match(/(?:^|\s|\()(19\d{2}|20[0-2]\d)(?:\)|\s|$)/);
  if (ym) {
    year = Number(ym[1]);
    const idx = s.indexOf(ym[0]);
    const before = s.slice(0, idx).trim();
    if (before.length >= 2) s = before;
  }
  s = s.replace(/[\(\[\{]\s*[\)\]\}]/g, "").replace(/\s+/g, " ").trim();
  return { title: s, year };
}

function extractQueryInfo(item) {
  const rawTitle = String(item.title || "");
  const folderPath = String(item.folder || "");
  const fullLower = (rawTitle + " " + folderPath + " " + (item.url || "")).toLowerCase();
  const isTvHint = /\b(s\d{1,2}e\d{1,3}|season\s*\d+|episode\s*\d+|tv\s+(?:mini\s+)?series|web\s+series|k-?drama|anime|cartoon)\b/i.test(fullLower);

  if (item.isDir) {
    const cleanName = rawTitle.replace(/\s*-?\s*\(?(1080p|720p|4k|2160p)\)?/gi, "").replace(/\s*-\s*$/, "").trim();
    const isPureYear = /^\(?\d{4}\)?(?:\s*(?:1080p|720p|&\s*before|before))?$/i.test(rawTitle.trim())
      || /^\(\d{4}\s*[-–]\s*\d{4}\)$/.test(rawTitle.trim());
    if (NAV_DIR_RE.test(cleanName) || NAV_DIR_RE.test(rawTitle.trim()) || isPureYear) {
      return { skipTmdb: true, mediaHint: isTvHint ? "tv" : "movie", title: rawTitle, year: null };
    }
    if (/dhaka-flix-8|software|games|tutorial/i.test(folderPath + "/" + rawTitle)) {
      return { skipTmdb: true, mediaHint: "folder", title: rawTitle, year: null };
    }
    const parsed = cleanSegmentTitle(rawTitle);
    return { skipTmdb: parsed.title.length < 2, mediaHint: isTvHint ? "tv" : "movie", title: parsed.title, year: parsed.year };
  }

  if (!item.isMedia) {
    return { skipTmdb: true, mediaHint: "file", title: rawTitle, year: null };
  }

  if (/dhaka-flix-8|software|games|tutorial/i.test(folderPath)) {
    return { skipTmdb: true, mediaHint: "file", title: rawTitle, year: null };
  }

  const parsedFile = cleanSegmentTitle(rawTitle);
  const segs = folderPath.split("/").filter(Boolean);
  let folderYear = null;
  let parentCandidate = "";
  for (let i = segs.length - 1; i >= 0; i--) {
    const seg = segs[i];
    if (/^(season\s*\d+|s\d{1,2}|episodes?|subs?|subtitles?|1080p|720p)$/i.test(seg)) continue;
    if (/^\(?\d{4}\)?(?:\s*(?:1080p|720p))?$/i.test(seg)) {
      const m = seg.match(/(19\d{2}|20[0-2]\d)/);
      if (m && !folderYear) folderYear = Number(m[1]);
      continue;
    }
    if (!NAV_DIR_RE.test(seg)) {
      const p = cleanSegmentTitle(seg);
      if (p.title.length >= 2) {
        parentCandidate = p.title;
        if (!folderYear && p.year) folderYear = p.year;
        break;
      }
    }
  }

  let bestTitle = parsedFile.title;
  let bestYear = parsedFile.year || folderYear;
  if ((isTvHint || bestTitle.length < 2 || /^(episode|ep|part)\s*\d+$/i.test(bestTitle)) && parentCandidate.length >= 2) {
    bestTitle = parentCandidate;
  }
  return { skipTmdb: bestTitle.length < 2, mediaHint: isTvHint ? "tv" : "movie", title: bestTitle, year: bestYear };
}

function normStr(s) {
  return String(s || "").toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
}

function scoreCandidate(queryTitle, queryYear, cand, isTv) {
  if (!cand || !cand.poster_path) return -1;
  const qt = normStr(queryTitle);
  const ct1 = normStr(isTv ? cand.name : cand.title);
  const ct2 = normStr(isTv ? cand.original_name : cand.original_title);
  let bestSim = 0;
  for (const ct of [ct1, ct2]) {
    if (!ct) continue;
    if (ct === qt) {
      bestSim = Math.max(bestSim, 1.0);
    } else {
      const qTokens = new Set(qt.split(" ").filter(Boolean));
      const cTokens = new Set(ct.split(" ").filter(Boolean));
      let inter = 0;
      for (const t of qTokens) if (cTokens.has(t)) inter++;
      const union = new Set([...qTokens, ...cTokens]).size || 1;
      let sim = inter / union;
      if (ct.startsWith(qt) || qt.startsWith(ct)) sim = Math.max(sim, 0.78);
      bestSim = Math.max(bestSim, sim);
    }
  }

  let score = bestSim;
  const dateStr = isTv ? cand.first_air_date : cand.release_date;
  const candYear = dateStr && /^\d{4}/.test(dateStr) ? Number(dateStr.slice(0, 4)) : null;
  if (queryYear && candYear) {
    const diff = Math.abs(queryYear - candYear);
    if (diff === 0) score += 0.25;
    else if (diff === 1) score += 0.1;
    else if (diff >= 3) score -= 0.4;
  }
  if ((cand.popularity || 0) > 10) score += 0.03;
  return score;
}

async function searchTmdbBest(info) {
  if (info.skipTmdb) return null;
  if (!creds.readToken && !creds.apiKey) return { error: true };
  await ensureGenres();
  tstats.searches++;

  const order = info.mediaHint === "tv" ? ["tv", "movie"] : (info.year ? ["movie", "tv"] : ["movie", "tv"]);
  let best = null;
  let bestScore = -1;
  let bestType = "movie";
  let anyResponse = false;
  let anyFail = false;
  let paused = false;

  for (const kind of order) {
    const qEnc = encodeURIComponent(info.title);
    const yearParam = info.year ? (kind === "movie" ? `&year=${info.year}` : `&first_air_date_year=${info.year}`) : "";
    const meta = { kind: "search" };
    let data = await tmdbFetchJson(`/search/${kind}?query=${qEnc}&include_adult=false&language=en-US${yearParam}`, meta);
    // without the year only after a real empty answer (a failed request is not "no results")
    if (data && Array.isArray(data.results) && data.results.length === 0 && yearParam) {
      data = await tmdbFetchJson(`/search/${kind}?query=${qEnc}&include_adult=false&language=en-US`, meta);
    }
    if (data && Array.isArray(data.results)) {
      anyResponse = true;
      for (const cand of data.results.slice(0, 8)) {
        const sc = scoreCandidate(info.title, info.year, cand, kind === "tv");
        if (sc > bestScore) {
          bestScore = sc;
          best = cand;
          bestType = kind;
        }
      }
    } else {
      anyFail = true;
      if (meta.paused) { paused = true; break; }
    }
    if (bestScore >= 0.85) break;
    if (kind === "tv" && info.mediaHint === "tv" && bestScore >= 0.58) break;
  }

  const good = !!best && bestScore >= 0.58 && !!best.poster_path;
  // a failed, rate-limited or paused request never becomes a cached "no match": the title is tried again later
  if (!anyResponse || (anyFail && !good)) return { error: true, paused };
  if (!good) return null;

  const isTv = bestType === "tv";
  const dateStr = isTv ? best.first_air_date : best.release_date;
  const year = dateStr && /^\d{4}/.test(dateStr) ? Number(dateStr.slice(0, 4)) : (info.year || null);
  const gmap = (isTv ? genreCache.tv : genreCache.movie) || {};
  const genres = Array.isArray(best.genre_ids) ? best.genre_ids.map((id) => gmap[String(id)]).filter(Boolean).slice(0, 3) : [];

  return {
    source: "tmdb",
    mediaType: bestType,
    tmdbId: best.id,
    title: (isTv ? best.name : best.title) || info.title,
    year,
    overview: String(best.overview || "").replace(/\s+/g, " ").trim(),
    genres,
    posterUrl: `${TMDB_IMG}/w342${best.poster_path}`,
  };
}

function rankGatewayImage(title, url) {
  const lower = (title + " " + url).toLowerCase();
  let score = 0;
  if (/poster|cover|folder|front|artwork/i.test(lower)) score += 50;
  if (/^(0+|000+|poster|cover|folder)\.(jpg|jpeg|png|webp)$/i.test(title)) score += 30;
  if (/\.(jpg|jpeg|png|webp)$/i.test(lower)) score += 15;
  if (/\.gif$/i.test(lower)) score -= 25;
  if (/thumb|screen|snap|vlcsnap|banner|backdrop|fanart|sample|preview|sprite|durl/i.test(lower)) score -= 45;
  return score;
}

async function findGatewayImagesForItem(item) {
  loadFolderImagesFromTsv();
  const folderUrl = item.isDir ? item.url : item.url.slice(0, item.url.lastIndexOf("/") + 1);
  let list = folderImagesMap.get(folderUrl);
  if (!list || list.length === 0) {
    const ctrl = new AbortController();
    const t = setTimeout(() => ctrl.abort(), 2500);
    try {
      const res = await fetch(folderUrl, { signal: ctrl.signal });
      clearTimeout(t);
      if (res.ok) {
        const html = await res.text();
        list = [];
        const seen = new Set();
        const re = /<a[^>]+href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/gi;
        let m;
        while ((m = re.exec(html)) !== null) {
          const href = m[1];
          if (href === ".." || href === "../" || href.startsWith("/_h5ai") || href.startsWith("?") || href.startsWith("#")) continue;
          let full;
          try { full = new URL(href, folderUrl).toString(); } catch { continue; }
          if (!/\.(jpg|jpeg|png|webp|gif|bmp|avif)$/i.test(full) || seen.has(full)) continue;
          seen.add(full);
          const title = decodeEntities(m[2].replace(/<[^>]+>/g, "")).trim() || safeDecode(full.split("/").pop() || "");
          list.push({ title, url: full });
        }
      }
    } catch {
      clearTimeout(t);
    }
  }
  if (!list || list.length === 0) return [];
  return [...list].sort((a, b) => rankGatewayImage(b.title, b.url) - rankGatewayImage(a.title, a.url));
}

async function downloadFile(url, destPath, referer) {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), 7000);
  try {
    const headers = {};
    if (referer) headers.Referer = referer;
    const res = await fetch(url, { headers, signal: ctrl.signal });
    clearTimeout(t);
    if (!res.ok) return false;
    const buf = Buffer.from(await res.arrayBuffer());
    if (buf.length < 400) return false;
    fs.writeFileSync(destPath, buf);
    return true;
  } catch {
    clearTimeout(t);
    return false;
  }
}

async function convertToBgra(inputPath, outPath, w, h, mode) {
  if (fs.existsSync(outPath)) {
    try {
      if (fs.statSync(outPath).size === w * h * 4) return { ok: true, dims: null };
    } catch {}
  }
  try {
    const vf = mode === "cover"
      ? `scale=${w}:${h}:flags=lanczos:force_original_aspect_ratio=increase,crop=${w}:${h},format=bgra`
      : `scale=${w}:${h}:flags=lanczos:force_original_aspect_ratio=decrease,pad=${w}:${h}:(ow-iw)/2:(oh-ih)/2:color=0x18141A,format=bgra`;
    await execFileAsync(MPV_COM, [
      "--no-config", "--msg-level=all=error", "--frames=1",
      `--vf=${vf}`, "--of=rawvideo", "--ovc=rawvideo", `--o=${outPath}`, inputPath,
    ], { timeout: 8000, windowsHide: true });
    if (fs.existsSync(outPath) && fs.statSync(outPath).size === w * h * 4) {
      // Preserve original-image shape selection; the native helper's 1px output
      // is identification-only. All displayed rasters above use Lanczos/area.
      let dims = null;
      if (fs.existsSync(IMAGE_PROBE_EXE)) {
        const probe = outPath + '.probe';
        try {
          const { stdout } = await execFileAsync(IMAGE_PROBE_EXE, [inputPath, probe, '1', '1', 'contain'], { timeout: 6000, windowsHide: true });
          const m = stdout.trim().match(/^(\d+)x(\d+)$/);
          if (m) dims = { w:Number(m[1]), h:Number(m[2]) };
        } catch { /* Identification must not discard a valid Lanczos raster. */ }
        finally { try { fs.unlinkSync(probe); } catch {} }
      }
      return { ok: true, dims };
    }
  } catch {}
  return { ok: false, dims: null };
}

// ---------------------------------------------------------------------------
// Persistent artwork/metadata cache (index v2, cache_index.json)
//   titles   "movie:<id>" | "tv:<id>"  -> one TMDB record + one poster file
//   assets   sha1(gateway image URL)   -> one downloaded gateway image
//   items    RMM Flix item URL           -> { kind: tmdb | gateway | none, ref }
//   searches normalized title query     -> TMDB title key (or no match)
// TMDB content is refreshed in the background after 30 days, is never served
// after 178 days, and is deleted by cleanup (well inside the 6-month limit).
// Cleanup only deletes files inside posters/ and bgra/ (plus the migrated
// legacy metadata.json after 7 days). Bookmarks and media are never touched.
// ---------------------------------------------------------------------------
const DAY = 24 * 3600 * 1000;
const HOUR = 3600 * 1000;
const TMDB_SOFT_TTL = 30 * DAY;
const TMDB_HARD_TTL = 178 * DAY;
const NONE_RECHECK = 7 * DAY; // a title without a TMDB match is searched again after a week at the earliest
const OFFLINE_RETRY = HOUR;
const ORPHAN_GRACE = HOUR;
const RETIRE_GRACE = DAY;
const LEGACY_KEEP = 7 * DAY;
const CLEANUP_INTERVAL = 6 * HOUR;
const CLEANUP_DELAY = Number(process.env.DFX_CLEANUP_DELAY_MS) || 15000;
const CLOCK_OFFSET = Number(process.env.DFX_CLOCK_OFFSET_MS) || 0; // test hook only
const INDEX_FILE = path.join(CACHE_ROOT, "cache_index.json");
const nowMs = () => Date.now() + CLOCK_OFFSET;

function emptyIndex() {
  return { version: 2, migratedAt: 0, lastCleanupAt: 0, titles: {}, assets: {}, items: {}, searches: {}, retired: {} };
}

let index = emptyIndex();
let indexSource = "new";
let cleanupDisabled = false;
let migrationStats = null;
let lastCleanup = null;

function saveIndexNow() {
  try {
    fs.writeFileSync(INDEX_FILE + ".tmp", JSON.stringify(index));
    fs.renameSync(INDEX_FILE + ".tmp", INDEX_FILE);
  } catch {}
}

let indexTimer = null;
function saveIndexSoon() {
  if (indexTimer) return;
  indexTimer = setTimeout(() => {
    indexTimer = null;
    saveIndexNow();
  }, 800);
}

function posterFsPath(file) {
  return path.join(POSTERS_DIR, file);
}

function bgraFsPath(base, w, h) {
  return path.join(BGRA_DIR, `${base}_px7_${w}x${h}.bgra`);
}

// Rounded poster corners for the library grid (mpv draws bitmap overlays above its OSD, so the corners must be
// transparent in the bitmap itself). A premultiplied-alpha copy of the plain BGRA with anti-aliased transparent
// corners, stored as <base>_r<radius>_<w>x<h>.bgra; cleanup treats it as part of <base>.
function roundedBgra(base, plain, w, h, r) {
  const out = bgraFsPath(`${base}_r${r}`, w, h);
  if (fileOk(out, w * h * 4)) return out;
  try {
    const buf = fs.readFileSync(plain);
    if (buf.length !== w * h * 4) return null;
    for (let y = 0; y < r; y++) {
      for (let x = 0; x < r; x++) {
        const dx = r - x - 0.5, dy = r - y - 0.5;
        const cov = Math.max(0, Math.min(1, r - Math.sqrt(dx * dx + dy * dy) + 0.5));
        if (cov >= 1) continue;
        for (const [px, py] of [[x, y], [w - 1 - x, y], [x, h - 1 - y], [w - 1 - x, h - 1 - y]]) {
          const i = (py * w + px) * 4;
          buf[i] = buf[i] * cov; buf[i + 1] = buf[i + 1] * cov; buf[i + 2] = buf[i + 2] * cov; buf[i + 3] = buf[i + 3] * cov;
        }
      }
    }
    writeFileAtomic(out, buf);
    return out;
  } catch {
    return null;
  }
}

function fileOk(p, size) {
  try {
    const st = fs.statSync(p);
    return st.isFile() && (size ? st.size === size : st.size > 0);
  } catch {
    return false;
  }
}

function listDir(dir) {
  try {
    return fs.readdirSync(dir);
  } catch {
    return [];
  }
}

function safeExt(p, fallback) {
  const e = path.extname(String(p || "")).toLowerCase();
  return /^[.][a-z0-9]{1,5}$/.test(e) ? e : fallback;
}

function posterPathFromUrl(u) {
  try {
    const p = new URL(u).pathname;
    const i = p.indexOf("/t/p/");
    if (i < 0) return p;
    const rest = p.slice(i + 5);
    const j = rest.indexOf("/");
    return j >= 0 ? rest.slice(j) : p;
  } catch {
    return "";
  }
}

function yearOf(dateStr, fallback) {
  return dateStr && /^[0-9]{4}/.test(dateStr) ? Number(dateStr.slice(0, 4)) : (fallback || null);
}

function cleanText(s) {
  return String(s || "").replace(/\s+/g, " ").trim();
}

function titleAge(t) {
  return nowMs() - (Number(t && t.fetchedAt) || 0);
}

function titleUsable(t) {
  return !!t && titleAge(t) < TMDB_HARD_TTL && !!t.file && fileOk(posterFsPath(t.file));
}

function titleRefreshDue(t) {
  if (!t || titleAge(t) < TMDB_SOFT_TTL) return false;
  return !(t.nextRetryAt && nowMs() < t.nextRetryAt);
}

function assetUsable(a) {
  return !!a && !!a.file && fileOk(posterFsPath(a.file));
}

function retire(rec) {
  if (!rec) return;
  const ts = nowMs();
  if (rec.base) index.retired[rec.base] = ts;
  if (rec.file) index.retired[rec.file] = ts;
}

// In-flight de-duplication: concurrent callers for the same key share one promise.
const inflight = { item: new Map(), search: new Map(), title: new Map(), refresh: new Map(), asset: new Map(), conv: new Map(), details: new Map() };
function once(map, key, fn) {
  if (map.has(key)) return map.get(key);
  const p = Promise.resolve().then(fn).finally(() => map.delete(key));
  map.set(key, p);
  return p;
}

function loadIndex() {
  if (fs.existsSync(INDEX_FILE)) {
    try {
      const parsed = JSON.parse(fs.readFileSync(INDEX_FILE, "utf8"));
      if (!parsed || parsed.version !== 2) throw new Error("unsupported index");
      index = { ...emptyIndex(), ...parsed };
      for (const k of ["titles", "assets", "items", "searches", "retired"]) {
        if (!index[k] || typeof index[k] !== "object") index[k] = {};
      }
      indexSource = "index";
      return;
    } catch {
      // Keep the unreadable index aside and do not delete any artwork this session.
      try { fs.renameSync(INDEX_FILE, `${INDEX_FILE}.corrupt-${Date.now()}`); } catch {}
      cleanupDisabled = true;
      index = emptyIndex();
      indexSource = "corrupt";
    }
  }
  migrateLegacy();
}

// One-time, in-place migration of the v1 metadata.json (keyed by item URL).
// Existing poster and BGRA files are reused under their current names.
function migrateLegacy() {
  const stats = { titles: 0, assets: 0, items: 0, skipped: 0 };
  for (const [url, e] of Object.entries(metaCache || {})) {
    if (!e || typeof e !== "object") { stats.skipped++; continue; }
    const checkedAt = Number(e.checkedAt) || nowMs();
    const file = e.posterFile ? path.basename(String(e.posterFile)) : "";
    if (e.source === "tmdb" && e.tmdbId && file && fileOk(posterFsPath(file))) {
      const type = e.mediaType === "tv" ? "tv" : "movie";
      const key = `${type}:${e.tmdbId}`;
      const t = index.titles[key];
      if (!t) {
        index.titles[key] = {
          type, id: e.tmdbId, title: e.title || "", year: e.year || null, overview: e.overview || "",
          genres: Array.isArray(e.genres) ? e.genres : [], posterPath: posterPathFromUrl(e.posterUrl),
          file, base: path.basename(file, path.extname(file)), fetchedAt: checkedAt,
        };
        stats.titles++;
      } else if (checkedAt < t.fetchedAt) {
        t.fetchedAt = checkedAt; // keep the oldest timestamp so retention is never extended
      }
      index.items[url] = { kind: "tmdb", ref: key, checkedAt };
      stats.items++;
    } else if (e.source === "gateway" && e.posterUrl && file && fileOk(posterFsPath(file))) {
      const id = hashKey(e.posterUrl);
      if (!index.assets[id]) {
        const base = path.basename(file, path.extname(file)).replace(/_gw$/, "");
        index.assets[id] = { url: e.posterUrl, file, base, fetchedAt: checkedAt };
        stats.assets++;
      }
      index.items[url] = { kind: "gateway", ref: id, mediaType: e.mediaType || "movie", title: e.title || "", year: e.year || null, checkedAt };
      stats.items++;
    } else if (e.source === "none") {
      index.items[url] = { kind: "none", mediaType: e.mediaType || "movie", title: e.title || "", year: e.year || null, checkedAt };
      stats.items++;
    } else {
      stats.skipped++;
    }
  }
  migrationStats = stats;
  if (stats.items > 0) {
    index.migratedAt = nowMs();
    indexSource = indexSource === "corrupt" ? "corrupt+legacy" : "legacy";
  }
  saveIndexNow();
}

async function fetchBuffer(url, referer) {
  if (url.startsWith(TMDB_IMG)) {
    if (pausedLeft() > 0) { tstats.imagesSkipped++; return null; }
    tstats.images++;
  }
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), 7000);
  try {
    const headers = {};
    if (referer) headers.Referer = referer;
    const res = await fetch(url, { headers, signal: ctrl.signal });
    if (!res.ok) return null;
    const buf = Buffer.from(await res.arrayBuffer());
    return buf.length >= 400 ? buf : null;
  } catch {
    return null;
  } finally {
    clearTimeout(t);
  }
}

function writeFileAtomic(p, buf) {
  fs.writeFileSync(p + ".part", buf);
  fs.renameSync(p + ".part", p);
}

// Store a TMDB title; poster files are content-addressed so identical artwork is never duplicated.
function storeTitle(key, r, buf) {
  const type = key.split(":")[0];
  const posterPath = posterPathFromUrl(r.posterUrl);
  const digest = crypto.createHash("sha1").update(buf).digest("hex").slice(0, 12);
  const base = `t_${type}_${r.tmdbId}_${digest}`;
  const file = base + safeExt(posterPath, ".jpg");
  if (!fileOk(posterFsPath(file))) writeFileAtomic(posterFsPath(file), buf);
  const prev = index.titles[key];
  const changed = !!prev && prev.base !== base;
  if (changed) retire(prev);
  delete index.retired[base];
  delete index.retired[file];
  index.titles[key] = {
    type, id: r.tmdbId, title: r.title || (prev && prev.title) || "", year: r.year || null,
    overview: r.overview || "", genres: Array.isArray(r.genres) ? r.genres : [],
    posterPath, file, base, fetchedAt: nowMs(),
    details: prev && prev.details, detailsAt: prev && prev.detailsAt,
    backdropFile: prev && prev.backdropFile, backdropBase: prev && prev.backdropBase,
  };
  saveIndexSoon();
  return changed ? "updated" : "revalidated";
}

async function ensureTitle(r) {
  const key = `${r.mediaType === "tv" ? "tv" : "movie"}:${r.tmdbId}`;
  const posterPath = posterPathFromUrl(r.posterUrl);
  const cur = index.titles[key];
  if (titleUsable(cur) && cur.posterPath === posterPath) return key;
  return once(inflight.title, key, async () => {
    const again = index.titles[key];
    if (titleUsable(again) && again.posterPath === posterPath) return key;
    const buf = await fetchBuffer(r.posterUrl, null);
    if (!buf) return titleUsable(again) ? key : null;
    storeTitle(key, r, buf);
    return key;
  });
}

function dropTitle(key) {
  retire(index.titles[key]);
  delete index.titles[key];
  for (const [u, it] of Object.entries(index.items)) {
    if (it && it.kind === "tmdb" && it.ref === key) delete index.items[u];
  }
  for (const [q, s] of Object.entries(index.searches)) {
    if (s && s.ref === key) delete index.searches[q];
  }
  saveIndexSoon();
}

// Re-validate a cached title by its TMDB id: refresh details and re-download the poster.
async function refreshTitle(key) {
  return once(inflight.refresh, key, async () => {
    const t = index.titles[key];
    if (!t) return "missing";
    const meta = { kind: "refresh" };
    const data = await tmdbFetchJson(`/${t.type}/${t.id}?language=en-US`, meta);
    if (!data) {
      if (meta.status === 404) { dropTitle(key); return "gone"; }
      t.nextRetryAt = nowMs() + OFFLINE_RETRY;
      saveIndexSoon();
      return "offline";
    }
    if (!data.poster_path) { dropTitle(key); return "gone"; }
    const isTv = t.type === "tv";
    const r = {
      mediaType: t.type,
      tmdbId: t.id,
      title: (isTv ? data.name : data.title) || t.title,
      year: yearOf(isTv ? data.first_air_date : data.release_date, t.year),
      overview: cleanText(data.overview),
      genres: Array.isArray(data.genres) ? data.genres.map((g) => g && g.name).filter(Boolean).slice(0, 3) : t.genres,
      posterUrl: `${TMDB_IMG}/w342${data.poster_path}`,
    };
    const buf = await fetchBuffer(r.posterUrl, null);
    if (!buf) {
      t.nextRetryAt = nowMs() + OFFLINE_RETRY;
      saveIndexSoon();
      return "offline";
    }
    return storeTitle(key, r, buf);
  });
}

// ---- Extended details (rating, runtime, director, cast) for the hover popup ----
function extractDetails(data, type) {
  const credits = data.credits || {};
  const crew = Array.isArray(credits.crew) ? credits.crew : [];
  const cast = Array.isArray(credits.cast) ? credits.cast : [];
  const directors = type === "tv"
    ? (Array.isArray(data.created_by) ? data.created_by : []).map((c) => c && c.name).filter(Boolean)
    : crew.filter((c) => c && c.job === "Director").map((c) => c.name).filter(Boolean);
  let runtime = Number(data.runtime) || 0;
  if (!runtime && Array.isArray(data.episode_run_time) && data.episode_run_time.length) runtime = Number(data.episode_run_time[0]) || 0;
  return {
    rating: Math.round((Number(data.vote_average) || 0) * 10) / 10,
    votes: Number(data.vote_count) || 0,
    released: String(data.release_date || data.first_air_date || ""),
    runtime,
    director: [...new Set(directors)].slice(0, 2),
    cast: cast.slice(0, 5).map((c) => c && c.name).filter(Boolean),
    genres: Array.isArray(data.genres) ? data.genres.map((g) => g && g.name).filter(Boolean).slice(0, 4) : [],
    seasons: Number(data.number_of_seasons) || 0,
    episodes: Number(data.number_of_episodes) || 0,
    overview: cleanText(data.overview),
    backdrop: typeof data.backdrop_path === "string" ? data.backdrop_path : "",
  };
}

function detailsFresh(t) {
  return !!(t && t.details && t.detailsAt && nowMs() - t.detailsAt < TMDB_SOFT_TTL);
}

// One TMDB call per title id (de-duplicated); failures back off for an hour.
function ensureDetails(key) {
  const t = index.titles[key];
  if (!t || detailsFresh(t)) return Promise.resolve(t ? t.details : null);
  if (t.detailsRetryAt && nowMs() < t.detailsRetryAt) return Promise.resolve(t.details || null);
  return once(inflight.details, key, async () => {
    const cur = index.titles[key];
    if (!cur) return null;
    const meta = { kind: "details" };
    const data = await tmdbFetchJson(`/${cur.type}/${cur.id}?language=en-US&append_to_response=credits`, meta);
    const now = index.titles[key];
    if (!now) return null;
    if (!data) { now.detailsRetryAt = nowMs() + (meta.paused ? Math.max(5000, pausedLeft()) : OFFLINE_RETRY); saveIndexSoon(); return now.details || null; }
    now.details = extractDetails(data, now.type);
    now.detailsAt = nowMs();
    delete now.detailsRetryAt;
    saveIndexSoon();
    return now.details;
  });
}

function detailsFor(url) {
  const it = index.items[url];
  const ref = it && (it.kind === "tmdb" ? it.ref : it.tmdbRef);
  if (!ref) return { status: it ? "none" : "unknown" };
  const t = index.titles[ref];
  if (!t) return { status: "unknown" };
  const base = { mediaType: t.type, title: t.title, year: t.year, overview: t.overview, genres: t.genres };
  if (detailsFresh(t)) return { status: "ready", ...base, ...t.details, overview: t.details.overview || t.overview };
  const backoff = t.detailsRetryAt && nowMs() < t.detailsRetryAt;
  // while TMDB is paused (HTTP 429 backoff or circuit breaker) the cached part is shown and nothing is queued
  if (!backoff && pausedLeft() === 0 && creds && (creds.readToken || creds.apiKey)) {
    ensureDetails(ref).catch(() => {});
    return { status: "loading", ...base, ...(t.details || {}) };
  }
  return { status: t.details ? "ready" : "partial", ...base, ...(t.details || {}) };
}

async function ensureAsset(url) {
  const id = hashKey(url);
  if (assetUsable(index.assets[id])) return id;
  return once(inflight.asset, id, async () => {
    if (assetUsable(index.assets[id])) return id;
    const buf = await fetchBuffer(url, GATEWAY_ORIGIN);
    if (!buf) return null;
    const base = `g_${id}`;
    const file = base + safeExt(url.split("?")[0], ".img");
    writeFileAtomic(posterFsPath(file), buf);
    index.assets[id] = { url, file, base, fetchedAt: nowMs() };
    saveIndexSoon();
    return id;
  });
}

function ensureBgra(base, file, w, h, mode) {
  const out = bgraFsPath(base, w, h);
  if (fileOk(out, w * h * 4)) return Promise.resolve({ ok: true, dims: null });
  if (conversionFailedRecently(out)) return Promise.resolve({ ok: false, dims: null });
  return once(inflight.conv, out, async () => {
    const res = await convertToBgra(posterFsPath(file), out, w, h, mode);
    if (res.ok) convFailures.delete(out);
    else convFailures.set(out, nowMs());
    return res;
  });
}

// A failed conversion is not retried for CONV_RETRY; the card shows its fallback meanwhile.
const CONV_RETRY = 10 * 60 * 1000;

// ---- Hero backdrops ----
// The TMDB backdrop_path comes from the same details call as the popup. Each backdrop is
// downloaded once per title and converted once per hero size. The BGRA is faded with
// premultiplied alpha (left and bottom edges) so it blends into the page and the hero
// text stays readable beside it. Files live in posters/ and bgra/ and are covered by cleanup.
const backdropFailures = new Map();
function fadeBackdrop(buf, w, h) {
  const fl = Math.max(1, w * 0.5), fr = Math.max(1, w * 0.04), fb = Math.max(1, h * 0.3), ft = Math.max(1, h * 0.05);
  const ss = (v) => { v = v < 0 ? 0 : v > 1 ? 1 : v; return v * v * (3 - 2 * v); };
  for (let y = 0; y < h; y++) {
    const fy = ss(Math.min((h - 1 - y) / fb, (y + 1) / ft));
    for (let x = 0; x < w; x++) {
      const f = fy * ss(Math.min(x / fl, (w - 1 - x) / fr));
      const i = (y * w + x) * 4;
      const c = f * 0.9;
      buf[i] = buf[i] * c; buf[i + 1] = buf[i + 1] * c; buf[i + 2] = buf[i + 2] * c; buf[i + 3] = buf[i + 3] * f;
    }
  }
  return buf;
}
function gatewayBackdrop(it, w, h) {
  if (it && it.kind === "gateway") {
    const art = index.assets[it.ref];
    if (!art || !art.file) return { status: "none" };
    const base = `g_bd_${hashKey(it.ref).slice(0, 12)}`;
    const out = bgraFsPath(base, w, h);
    if (fileOk(out, w * h * 4)) return { status: "ready", bgraPath: out, w, h };
    const failedAt = backdropFailures.get(out);
    if (failedAt && nowMs() - failedAt < CONV_RETRY) return { status: "none" };
    once(inflight.conv, out, async () => {
      const tmp = out + ".raw";
      const result = await convertToBgra(posterFsPath(art.file), tmp, w, h, "cover");
      if (!result.ok) { backdropFailures.set(out, nowMs()); try { fs.unlinkSync(tmp); } catch {} return; }
      writeFileAtomic(out, fadeBackdrop(fs.readFileSync(tmp), w, h));
      try { fs.unlinkSync(tmp); } catch {}
      backdropFailures.delete(out);
    }).catch(() => backdropFailures.set(out, nowMs()));
    return { status: "loading" };
  }
  return { status: "none" };
}
function backdropFor(url, w, h) {
  const it = index.items[url];
  const ref = CFG.tmdbEnabled && it && (it.kind === "tmdb" ? it.ref : it.tmdbRef);
  if (!ref) return it && it.kind === "gateway" ? gatewayBackdrop(it, w, h) : { status: it ? "none" : "unknown" };
  const t = index.titles[ref];
  if (!t) return { status: "unknown" };
  const hasKey = !!t.details && Object.prototype.hasOwnProperty.call(t.details, "backdrop");
  if (!hasKey) {
    if (!creds || !(creds.readToken || creds.apiKey)) return gatewayBackdrop(it, w, h);
    if (t.detailsRetryAt && nowMs() < t.detailsRetryAt) return gatewayBackdrop(it, w, h);
    if (t.details && detailsFresh(t)) t.detailsAt = 0; // one refetch adds backdrop_path to older cached details
    ensureDetails(ref).catch(() => {});
    return { status: "loading" };
  }
  const bp = t.details.backdrop;
  if (!bp) return gatewayBackdrop(it, w, h);
  const base = `b_${t.type}_${t.id}_${hashKey(bp).slice(0, 10)}`;
  const out = bgraFsPath(base, w, h);
  if (fileOk(out, w * h * 4)) return { status: "ready", bgraPath: out, w, h };
  const failedAt = backdropFailures.get(out);
  if (failedAt && nowMs() - failedAt < CONV_RETRY) return { status: "none" };
  once(inflight.conv, out, async () => {
    const file = base + safeExt(bp, ".jpg");
    if (!fileOk(posterFsPath(file))) {
      const buf = await fetchBuffer(`${TMDB_IMG}/w1280${bp}`, null);
      if (!buf) { backdropFailures.set(out, nowMs()); return; }
      writeFileAtomic(posterFsPath(file), buf);
    }
    const cur = index.titles[ref];
    if (cur && (cur.backdropFile !== file || cur.backdropBase !== base)) {
      cur.backdropFile = file;
      cur.backdropBase = base;
      saveIndexSoon();
    }
    const tmp = out + ".raw";
    const res = await convertToBgra(posterFsPath(file), tmp, w, h, "cover");
    if (!res.ok) { backdropFailures.set(out, nowMs()); try { fs.unlinkSync(tmp); } catch {} return; }
    writeFileAtomic(out, fadeBackdrop(fs.readFileSync(tmp), w, h));
    try { fs.unlinkSync(tmp); } catch {}
    backdropFailures.delete(out);
  }).catch(() => backdropFailures.set(out, nowMs()));
  return { status: "loading" };
}
const convFailures = new Map();
function conversionFailedRecently(out) {
  const ts = convFailures.get(out);
  return !!ts && nowMs() - ts < CONV_RETRY;
}

// New title searches per hour are capped (SEARCH_BUDGET), so even a faulty caller can never walk the whole index.
const searchTimes = [];
let budgetWarnedAt = 0;
function takeSearchBudget() {
  const now = Date.now();
  while (searchTimes.length > 0 && now - searchTimes[0] >= SEARCH_WINDOW) searchTimes.shift();
  if (searchTimes.length >= SEARCH_BUDGET) return false;
  searchTimes.push(now);
  return true;
}

// allow=false (cache context): only cached search results are used and nothing is sent to TMDB.
// A forced lookup (Ctrl+R) that fails keeps the cached title: TMDB being down never removes metadata or artwork.
async function resolveTmdb(info, force, allow) {
  if (!CFG.tmdbEnabled) return { key: null };
  const qk = `${info.mediaHint}|${normStr(info.title)}|${info.year || ""}`;
  const s = index.searches[qk];
  const cached = () => { const c = index.searches[qk]; return c && c.ref && titleUsable(index.titles[c.ref]) ? c.ref : null; };
  if (force && pausedLeft() > 0) force = false;
  if (cached() && !(force && allow)) return { key: cached() };
  if (!allow) return { key: null, untried: !s || !!s.ref };
  if (!force && s && !s.ref && nowMs() - (s.checkedAt || 0) < NONE_RECHECK) return { key: null };
  return once(inflight.search, qk, async () => {
    if (!takeSearchBudget()) {
      tstats.skippedBudget++;
      if (Date.now() - budgetWarnedAt > 60000) {
        budgetWarnedAt = Date.now();
        console.error(`tmdb: the limit of ${SEARCH_BUDGET} new title searches per hour is reached; further lookups wait`);
      }
      if (cached()) return { key: cached() };
      return { key: null, offline: true, retryIn: Math.max(60000, SEARCH_WINDOW - (Date.now() - searchTimes[0])) };
    }
    for (let attempt = 0; ; attempt++) {
      const r = await searchTmdbBest(info);
      if (r && r.error) {
        // only a short 429 backoff (or a probe in flight) is waited out; an open circuit breaker is never waited for
        // here: the title is retried later by a homepage/search re-check
        const left = pausedLeft();
        if (r.paused && attempt < 3 && breakerLeft() === 0 && backoffLeft() <= 10000) {
          await new Promise((res) => setTimeout(res, Math.max(left, 500) + 50));
          continue;
        }
        if (cached()) return { key: cached() };
        return { key: null, offline: true, retryIn: r.paused ? Math.max(5000, left) : OFFLINE_RETRY };
      }
      if (!r) {
        index.searches[qk] = { ref: null, checkedAt: nowMs() };
        saveIndexSoon();
        return { key: null };
      }
      const key = await ensureTitle(r);
      if (!key) return cached() ? { key: cached() } : { key: null, offline: true, retryIn: OFFLINE_RETRY };
      index.searches[qk] = { ref: key, checkedAt: nowMs() };
      saveIndexSoon();
      return { key };
    }
  });
}

function resolveItem(item, w, h, force, allow) {
  return once(inflight.item, (allow ? "t|" : "c|") + item.url, () => resolveItemNow(item, w, h, force, allow));
}

// The picture inside the media folder as the card art. Up to 4 candidate images are decoded (ensureBgra also gives their
// size) and pickPoster() chooses by shape (portrait ~2:3 first), not by file name. Returns true when the item record was set.
async function tryFolderPicture(item, info, w, h, retryTmdbAt, pending) {
  if (item.isSub || (item.isDir && info.skipTmdb)) return false;
  const candidates = await findGatewayImagesForItem(item);
  const viable = [];
  let order = 0;
  for (const cand of candidates.slice(0, 4)) {
    const rank = rankGatewayImage(cand.title, cand.url);
    if (rank < -20) continue;
    const id = await ensureAsset(cand.url);
    const a = id ? index.assets[id] : null;
    if (!a) continue;
    const conv = await ensureBgra(a.base, a.file, w, h, "contain");
    if (!conv.ok) continue;
    if (conv.dims) a.dims = conv.dims;
    viable.push({ id, rank, dims: a.dims || null, order: order++ });
  }
  const best = pickPoster(viable);
  if (!best) return false;
  index.items[item.url] = {
    kind: "gateway", ref: best.id, mediaType: item.isDir ? "folder" : info.mediaHint,
    title: info.title || item.title, year: info.year || null, checkedAt: nowMs(), retryTmdbAt, ...pending,
  };
  saveIndexSoon();
  return true;
}

async function resolveItemNow(item, w, h, force, allow) {
  const url = item.url;
  const info = extractQueryInfo(item);
  let offline = false;
  let untried = false;
  let retryIn = OFFLINE_RETRY;

  // Folder artwork always remains the card poster; optional TMDB may add metadata.
  let folderFound = false;
  if (CFG.posterSource === "folder" && !item.isImg) {
    folderFound = await tryFolderPicture(item, info, w, h, 0, {});
    if (folderFound && !CFG.tmdbEnabled) return;
  }

  if (CFG.tmdbEnabled && !info.skipTmdb) {
    const t = await resolveTmdb(info, force, allow);
    if (t.key && force && allow && pausedLeft() === 0) await refreshTitle(t.key);
    if (t.key && index.titles[t.key]) {
      if (folderFound) index.items[url].tmdbRef = t.key;
      else index.items[url] = { kind: "tmdb", ref: t.key, checkedAt: nowMs() };
      saveIndexSoon();
      return;
    }
    offline = !!t.offline;
    untried = !!t.untried;
    if (t.retryIn) retryIn = t.retryIn;
  }
  const retryTmdbAt = offline ? nowMs() + retryIn : 0;
  // tmdbUntried: TMDB was not asked (cache context); a later homepage or search context looks the title up
  const pending = untried ? { tmdbUntried: true } : {};
  if (folderFound) {
    Object.assign(index.items[url], { retryTmdbAt, tmdbCheckedAt: nowMs(), ...pending });
    saveIndexSoon();
    return;
  }

  if (item.isImg) {
    const id = await ensureAsset(url);
    if (id) {
      index.items[url] = { kind: "gateway", ref: id, mediaType: "image", title: item.title, year: null, checkedAt: nowMs(), retryTmdbAt };
      saveIndexSoon();
      return;
    }
  }

  if (await tryFolderPicture(item, info, w, h, retryTmdbAt, pending)) return;

  // A failed lookup (offline, HTTP 429, paused, search limit) is retried after retryIn instead of NONE_RECHECK.
  const checkedAt = offline ? nowMs() - NONE_RECHECK + retryIn : nowMs();
  index.items[url] = {
    kind: "none", mediaType: item.isDir ? "folder" : info.mediaHint,
    title: info.title || item.title, year: info.year || null, checkedAt, ...pending,
  };
  saveIndexSoon();
}

function validItemRecord(url) {
  const it = index.items[url];
  if (!it) return null;
  if (it.kind === "tmdb") return CFG.tmdbEnabled && titleUsable(index.titles[it.ref]) ? it : null;
  if (it.kind === "gateway") return assetUsable(index.assets[it.ref]) ? it : null;
  return it.kind === "none" ? it : null;
}

// Server artwork is letterboxed ("contain") by default; the library grid (fill) crops portrait artwork to the
// 2:3 frame instead (aspect 0.45-0.9, or unknown). Wide images keep "contain" so nothing important is cut off.
function portraitish(d) {
  if (!d || !(d.w > 0) || !(d.h > 0)) return true;
  const a = d.w / d.h;
  return a >= 0.45 && a <= 0.9;
}
function artFor(it, fill) {
  if (it.kind === "tmdb") {
    const t = index.titles[it.ref];
    return { base: t.base, file: t.file, mode: "cover" };
  }
  if (it.kind === "gateway") {
    const a = index.assets[it.ref];
    if (fill && portraitish(a.dims)) return { base: `${a.base}_c`, file: a.file, mode: "cover" };
    return { base: a.base, file: a.file, mode: "contain" };
  }
  return null;
}

function displayFor(it, item) {
  if (it && it.kind === "tmdb") {
    const t = index.titles[it.ref];
    if (titleUsable(t)) {
      return { source: "tmdb", mediaType: t.type, title: t.title || item.title, year: t.year || null, genres: t.genres || [], overview: t.overview || "" };
    }
  } else if (it && (it.kind === "gateway" || it.kind === "none")) {
    const t = CFG.tmdbEnabled && it.tmdbRef && index.titles[it.tmdbRef];
    if (t && titleUsable(t)) return { source: "gateway", mediaType: t.type, title: t.title || it.title || item.title,
      year: t.year || it.year || null, genres: t.genres || [], overview: t.overview || "" };
    return { source: it.kind, mediaType: it.mediaType || "movie", title: it.title || item.title, year: it.year || null, genres: [], overview: "" };
  }
  return { source: "loading", mediaType: item.isDir ? "folder" : "movie", title: item.title, year: null, genres: [], overview: "" };
}

// Foreground jobs (visible items) always run before background refreshes.
const fgQueue = [];
const fgJobs = new Map();
const bgQueue = [];
const bgKeys = new Set();
let fgRunning = 0;
let bgRunning = 0;
const MAX_CONCURRENT = 3;
const MAX_BACKGROUND = 1;

// fill: the library grid's cover-cropped variant (sizes are "WxH" or "WxH:c")
function enqueueItem(item, w, h, force, allow, fill) {
  const size = `${w}x${h}${fill ? ":c" : ""}`;
  const job = fgJobs.get(item.url);
  if (job) {
    job.sizes.add(size);
    if (force) job.force = true;
    if (allow) job.allow = true;
    return;
  }
  fgJobs.set(item.url, { item: { ...item }, sizes: new Set([size]), force: !!force, allow: !!allow });
  fgQueue.push(item.url);
}

// Background refreshes and re-checks: at most BG_SESSION_MAX per player session (the worker exits with the player).
let bgSession = 0;
function enqueueBackground(key, fn) {
  if (bgKeys.has(key)) return;
  if (bgSession >= BG_SESSION_MAX) { tstats.bgCapped++; return; }
  bgSession++;
  tstats.bgQueued++;
  bgKeys.add(key);
  bgQueue.push({ key, fn });
}

async function processItem(job) {
  const { item } = job;
  const [w0, h0] = [...job.sizes][0].split(":")[0].split("x").map(Number);
  let it = job.force ? null : validItemRecord(item.url);
  if (!it || (job.allow && it.tmdbUntried) || (CFG.tmdbEnabled && job.allow && it.kind === "gateway" && !it.tmdbRef && !it.tmdbCheckedAt)) {
    await resolveItem(item, w0, h0, job.force, job.allow);
    it = validItemRecord(item.url);
  }
  if (!it) return;
  for (const size of job.sizes) {
    const [dim, variant] = size.split(":");
    const art = artFor(it, variant === "c");
    if (!art) break;
    const [w, h] = dim.split("x").map(Number);
    await ensureBgra(art.base, art.file, w, h, art.mode);
  }
}

// The player's heartbeat (cache\playback_state.json, also read by the indexer); fresh = written in the last 15 s.
// Background TMDB work (refreshes, re-checks) waits while a video plays.
let pbState = { t: 0, v: false };
function playbackActive() {
  const now = Date.now();
  if (now - pbState.t < 2000) return pbState.v;
  let v = false;
  try {
    const s = JSON.parse(fs.readFileSync(PLAYBACK_STATE, "utf8"));
    v = !!s && s.playing === true && s.closed !== true && now - Number(s.at) < 15000;
  } catch {}
  pbState = { t: now, v };
  return v;
}
let pumpTimer = null;

function pumpQueue() {
  while (fgQueue.length > 0 && fgRunning + bgRunning < MAX_CONCURRENT) {
    const url = fgQueue.shift();
    const job = fgJobs.get(url);
    if (!job) continue;
    fgRunning++;
    processItem(job)
      .catch(() => {})
      .finally(() => {
        fgRunning--;
        fgJobs.delete(url);
        pumpQueue();
      });
  }
  if (fgQueue.length === 0 && bgQueue.length > 0 && bgRunning === 0 && playbackActive()) {
    tstats.playbackDeferrals++;
    if (!pumpTimer) pumpTimer = setTimeout(() => { pumpTimer = null; pumpQueue(); }, 5000);
    return;
  }
  while (fgQueue.length === 0 && bgQueue.length > 0 && bgRunning < MAX_BACKGROUND && fgRunning + bgRunning < MAX_CONCURRENT) {
    const job = bgQueue.shift();
    bgRunning++;
    Promise.resolve()
      .then(job.fn)
      .catch(() => {})
      .finally(() => {
        bgRunning--;
        bgKeys.delete(job.key);
        pumpQueue();
      });
  }
}

// Synchronous cache lookup: valid cached artwork is returned immediately. allow=false never queues TMDB work.
function describe(item, w, h, force, allow, radius) {
  const it = force ? null : validItemRecord(item.url);
  const out = { ...displayFor(it || (CFG.tmdbEnabled ? index.items[item.url] : null), item), bgraPath: "", w, h, r: radius || undefined };
  if (!it) return { ...out, status: "loading", needsJob: true };
  if (CFG.tmdbEnabled && allow && it.kind === "gateway" && !it.tmdbRef && !it.tmdbCheckedAt)
    return { ...out, status: "loading", needsJob: true };
  const art = artFor(it, !!radius);
  if (art) {
    const p = bgraFsPath(art.base, w, h);
    if (fileOk(p, w * h * 4)) out.bgraPath = (radius && roundedBgra(art.base, p, w, h, radius)) || p;
    else if (!conversionFailedRecently(p)) return { ...out, status: "loading", needsJob: true };
  }
  if (it.tmdbUntried) {
    // seen only while browsing folders so far: a homepage or search context looks it up now
    if (allow) return { ...out, status: "loading", needsJob: true };
    tstats.cacheOnlyAnswers++;
    return { ...out, status: "ready", tmdbPending: true };
  }
  if (!allow) return { ...out, status: "ready" };
  if (it.kind === "tmdb") {
    const key = it.ref;
    if (titleRefreshDue(index.titles[key])) enqueueBackground(`refresh|${key}`, () => refreshTitle(key));
  } else if ((it.kind === "none" && nowMs() - (it.checkedAt || 0) >= NONE_RECHECK)
    || (it.kind === "gateway" && it.retryTmdbAt && nowMs() >= it.retryTmdbAt)) {
    const snap = { ...item };
    enqueueBackground(`item|${item.url}`, () => resolveItem(snap, w, h, false, true)); // re-check: homepage/search only
  }
  return { ...out, status: "ready" };
}

function safeUnlink(dir, name) {
  if (!name || name !== path.basename(name)) return -1;
  const root = path.resolve(dir);
  const full = path.resolve(root, name);
  if (path.dirname(full) !== root) return -1;
  try {
    const st = fs.statSync(full);
    if (!st.isFile()) return -1;
    fs.unlinkSync(full);
    return st.size;
  } catch {
    return -1;
  }
}

function olderThan(dir, name, ms) {
  try {
    const st = fs.statSync(path.join(dir, name));
    return st.isFile() && nowMs() - st.mtimeMs >= ms;
  } catch {
    return false;
  }
}

// Remove expired TMDB data and orphaned artwork. Only posters/ and bgra/ files are deleted.
function runCleanup() {
  const st = {
    at: new Date(nowMs()).toISOString(), skipped: false, expiredTitles: 0, missingTitles: 0,
    droppedItems: 0, droppedSearches: 0, droppedAssets: 0, posterFilesRemoved: 0, bgraFilesRemoved: 0, bytesFreed: 0,
  };
  if (cleanupDisabled) {
    st.skipped = true;
    lastCleanup = st;
    return st;
  }
  const now = nowMs();

  for (const [key, t] of Object.entries(index.titles)) {
    if (!t || titleAge(t) >= TMDB_HARD_TTL) {
      retire(t);
      delete index.titles[key];
      st.expiredTitles++;
    } else if (!t.file || !fileOk(posterFsPath(t.file))) {
      delete index.titles[key];
      st.missingTitles++;
    }
  }

  const usedAssets = new Set();
  for (const [u, it] of Object.entries(index.items)) {
    const bad = !it || (it.kind === "tmdb" && !index.titles[it.ref]) || (it.kind === "gateway" && !index.assets[it.ref]);
    if (bad) {
      delete index.items[u];
      st.droppedItems++;
      continue;
    }
    if (it.kind === "gateway") usedAssets.add(it.ref);
  }
  for (const [q, s] of Object.entries(index.searches)) {
    if (!s || (s.ref && !index.titles[s.ref]) || (!s.ref && now - (s.checkedAt || 0) >= TMDB_HARD_TTL)) {
      delete index.searches[q];
      st.droppedSearches++;
    }
  }
  for (const [id, a] of Object.entries(index.assets)) {
    if (usedAssets.has(id)) continue;
    if (a && now - (Number(a.fetchedAt) || 0) < ORPHAN_GRACE) continue;
    delete index.assets[id];
    st.droppedAssets++;
  }
  for (const [k, ts] of Object.entries(index.retired)) {
    if (now - (Number(ts) || 0) >= RETIRE_GRACE) delete index.retired[k];
  }

  const refFiles = new Set();
  const refBases = new Set();
  for (const r of [...Object.values(index.titles), ...Object.values(index.assets)]) {
    if (r && r.file) refFiles.add(r.file);
    if (r && r.base) refBases.add(r.base);
    if (r && r.backdropFile) refFiles.add(r.backdropFile);
    if (r && r.backdropBase) refBases.add(r.backdropBase);
  }
  for (const name of listDir(POSTERS_DIR)) {
    if (refFiles.has(name) || index.retired[name] || !olderThan(POSTERS_DIR, name, ORPHAN_GRACE)) continue;
    const freed = safeUnlink(POSTERS_DIR, name);
    if (freed >= 0) { st.posterFilesRemoved++; st.bytesFreed += freed; }
  }
  for (const name of listDir(BGRA_DIR)) {
    const m = name.match(/^(.+)_([0-9]+)x([0-9]+)[.]bgra$/);
    const b = m ? m[1].replace(/_r[0-9]+$/, "").replace(/_c$/, "") : ""; // cover-cropped and rounded copies belong to their base
    if (!m || refBases.has(m[1]) || refBases.has(b) || index.retired[m[1]] || index.retired[b] || !olderThan(BGRA_DIR, name, ORPHAN_GRACE)) continue;
    const freed = safeUnlink(BGRA_DIR, name);
    if (freed >= 0) { st.bgraFilesRemoved++; st.bytesFreed += freed; }
  }

  if (index.migratedAt && now - index.migratedAt >= LEGACY_KEEP && fs.existsSync(META_FILE)) {
    const freed = safeUnlink(CACHE_ROOT, path.basename(META_FILE));
    if (freed >= 0) { st.legacyMetadataRemoved = true; st.bytesFreed += freed; }
  }
  if (olderThan(CACHE_ROOT, path.basename(GENRE_FILE), TMDB_HARD_TTL)) {
    genreCache = { movie: {}, tv: {} };
    genresLoaded = false;
    safeUnlink(CACHE_ROOT, path.basename(GENRE_FILE));
    st.genresExpired = true;
  }

  st.kept = {
    titles: Object.keys(index.titles).length, assets: Object.keys(index.assets).length,
    items: Object.keys(index.items).length, searches: Object.keys(index.searches).length,
  };
  index.lastCleanupAt = now;
  saveIndexNow();
  lastCleanup = st;
  return st;
}

function tmdbStats() {
  const now = Date.now();
  return {
    ...tstats, byKind: { ...tstats.byKind }, byStatus: { ...tstats.byStatus }, credentials: CRED_SOURCE,
    paused: pausedLeft() > 0, backoffMs: backoffLeft(), breaker: { open: breakerLeft() > 0, leftMs: breakerLeft(), level: cbLevel, failsInRow: cbFails },
    budget: { perHour: SEARCH_BUDGET, used: searchTimes.filter((t) => now - t < SEARCH_WINDOW).length },
    background: { sessionMax: BG_SESSION_MAX, sessionUsed: bgSession },
    playbackActive: playbackActive(),
  };
}

function cacheStats() {
  const titles = Object.values(index.titles);
  return {
    indexSource, cleanupDisabled, migration: migrationStats, lastCleanup,
    ttlDays: { refresh: TMDB_SOFT_TTL / DAY, max: TMDB_HARD_TTL / DAY },
    counts: {
      titles: titles.length, assets: Object.keys(index.assets).length, items: Object.keys(index.items).length,
      searches: Object.keys(index.searches).length, retired: Object.keys(index.retired).length,
    },
    titlesRefreshDue: titles.filter(titleRefreshDue).length,
    titlesExpired: titles.filter((t) => titleAge(t) >= TMDB_HARD_TTL).length,
    queue: { foreground: fgJobs.size, background: bgQueue.length + bgRunning },
    files: { posters: listDir(POSTERS_DIR).length, bgra: listDir(BGRA_DIR).length },
    tmdb: tmdbStats(),
  };
}

function sendJson(res, obj) {
  res.writeHead(200, { "Content-Type": "application/json" });
  res.end(JSON.stringify(obj));
}

loadIndex();

// The worker only ever talks to the local player (curl from mpv) and the launcher, over loopback. A web page open in
// the user's browser must not be able to drive it (it can fetch URLs and write the cache), so a request is refused when
//  - it carries a browser Origin, or Sec-Fetch-Site other than "none"/"same-origin" (any cross-site fetch/form post),
//  - its Host header is not a loopback address (DNS rebinding), or
//  - it is a POST that is not application/json (a plain cross-site form cannot send that without a preflight we refuse).
const LOOPBACK_HOST = /^(127\.0\.0\.1|localhost|\[::1\])(:\d+)?$/i;
const MAX_BODY = 512 * 1024;
function requestAllowed(req) {
  if (req.headers.origin) return false;
  const site = req.headers["sec-fetch-site"];
  if (site && site !== "none" && site !== "same-origin") return false;
  if (!LOOPBACK_HOST.test(String(req.headers.host || ""))) return false;
  if (req.method === "POST" && !/^application\/json\b/i.test(String(req.headers["content-type"] || ""))) return false;
  return true;
}

const server = http.createServer((req, res) => {
  if (!requestAllowed(req)) { res.writeHead(403); res.end(); return; }
  // cap request bodies: every handler below accumulates them in memory
  let bodyBytes = 0;
  req.on("data", (c) => { bodyBytes += c.length; if (bodyBytes > MAX_BODY) { res.writeHead(413); res.end(); req.destroy(); } });
  if (req.method === "GET" && req.url === "/health") {
    sendJson(res, { ok: true, cached: Object.keys(index.items).length, pending: fgJobs.size, titles: Object.keys(index.titles).length });
    return;
  }
  if (req.method === 'GET' && req.url === '/download/list') {
    sendJson(res, downloads.list()); return;
  }
  if (req.method === 'POST' && req.url === '/clipboard') {
    let body = '';
    req.on('data', chunk => { if (bodyBytes <= MAX_BODY) body += chunk; });
    req.on('end', async () => {
      if (res.writableEnded) return;
      try {
        const payload = JSON.parse(body);
        sendJson(res, await writeClipboard(payload?.text, { fixture: browseFixture }));
      } catch (e) { sendJson(res, { error: e.message }); }
    });
    return;
  }
  if (req.method === 'POST' && /^\/download\/(start|pause|resume|cancel|open|probe|files|folder-picker)$/.test(req.url)) {
    const action = req.url.slice('/download/'.length);
    let body = '';
    req.on('data', chunk => { if (bodyBytes <= MAX_BODY) body += chunk; });
    req.on('end', async () => {
      if (res.writableEnded) return;
      try {
        const payload = JSON.parse(body || '{}');
        if (!payload || typeof payload !== 'object' || Array.isArray(payload)) throw new Error('Expected a JSON object');
        if (action === 'start') { const job = downloads.enqueue(payload); downloads.tick(); sendJson(res, { ok: true, job }); }
        else if (action === 'probe') sendJson(res, await probeUrl(payload.url, browseFixture));
        else if (action === 'files') {
          const entries = await gatewayBrowser.directory(payload.url);
          sendJson(res, { files: entries.filter(entry => entry.isMedia || entry.isSub), folders: entries.filter(entry => entry.isDir).length });
        }
        else if (action === 'folder-picker') sendJson(res, await pickDownloadFolder(payload.dir));
        else sendJson(res, { ok: true, job: await downloads.action({ action, id: payload.id }) });
      } catch (e) { sendJson(res, { error: e.message }); }
    });
    return;
  }
  if (req.method === "GET" && req.url === "/browse/categories") {
    gatewayBrowser.categories().then(data => sendJson(res, data)).catch(e => sendJson(res, { error: e.message }));
    return;
  }
  if (req.method === "POST" && req.url === "/browse/list") {
    let body = '';
    req.on('data', chunk => { if (bodyBytes <= MAX_BODY) body += chunk; });
    req.on('end', async () => {
      if (res.writableEnded) return;
      try { sendJson(res, await gatewayBrowser.list(JSON.parse(body))); }
      catch (e) { sendJson(res, { error: e.message }); }
    });
    return;
  }
  if (req.method === "GET" && req.url === "/tmdb-stats") {
    sendJson(res, tmdbStats());
    return;
  }
  if (TEST_GUARD && req.method === "POST" && req.url === "/tmdb-stats/reset") {
    Object.assign(tstats, newStats());
    sendJson(res, { ok: true });
    return;
  }
  if (req.method === "GET" && req.url === "/stats") {
    sendJson(res, cacheStats());
    return;
  }
  if (req.method === "POST" && req.url === "/cleanup") {
    let st;
    try { st = runCleanup(); } catch (e) { st = { error: String((e && e.message) || e) }; }
    sendJson(res, st);
    return;
  }
  if (req.method === "POST" && req.url === "/details") {
    let body = "";
    req.on("data", (chunk) => { body += chunk; });
    req.on("end", () => {
      let payload = {};
      try { payload = JSON.parse(body || "{}"); } catch {}
      const urls = Array.isArray(payload.urls) ? payload.urls.slice(0, 20) : [];
      const results = {};
      let pending = 0;
      for (const u of urls) {
        if (typeof u !== "string" || !u) continue;
        let d;
        try { d = CFG.tmdbEnabled ? detailsFor(u) : { status: "unknown" }; } catch { d = { status: "unknown" }; }
        if (d.status === "loading") pending++;
        results[u] = d;
      }
      sendJson(res, { pending, results });
    });
    return;
  }
  if (req.method === "POST" && req.url === "/backdrop") {
    let body = "";
    req.on("data", (chunk) => { body += chunk; });
    req.on("end", () => {
      let payload = {};
      try { payload = JSON.parse(body || "{}"); } catch {}
      const w = Math.max(200, Math.min(1600, Math.round(Number(payload.width) || 0)));
      const h = Math.max(100, Math.min(900, Math.round(Number(payload.height) || 0)));
      let d;
      try {
        d = (typeof payload.url === "string" && payload.url) ? backdropFor(payload.url, w, h) : { status: "none" };
      } catch { d = { status: "none" }; }
      sendJson(res, d);
    });
    return;
  }
  if (req.method === "POST" && req.url === "/resolve") {
    let body = "";
    req.on("data", (chunk) => { body += chunk; });
    req.on("end", () => {
      let payload = {};
      try { payload = JSON.parse(body || "{}"); } catch {}
      const w = Math.max(60, Math.min(400, Number(payload.width) || 120));
      const h = Math.max(90, Math.min(600, Number(payload.height) || 180));
      const forceRefresh = payload.forceRefresh === true;
      // corner radius for the library grid's rounded posters (0 = square, as before)
      const radius = Math.max(0, Math.min(24, Math.round(Number(payload.radius) || 0)));
      // TMDB context from the player: "home" (homepage cards) or "search" (results of a finished search); anything
      // else, including folder browsing and callers that send nothing, is answered from the cache only.
      const ctx = payload.tmdb === "home" || payload.tmdb === "search" ? payload.tmdb : "cache";
      const items = Array.isArray(payload.items) ? payload.items : [];
      const results = {};
      let loading = 0;
      let allowed = 0;
      for (const item of items) {
        if (!item || !item.url) continue;
        const iw = Math.round(Math.max(60,Math.min(1200,Number(item.width)||w)));
        const ih = Math.round(Math.max(90,Math.min(1800,Number(item.height)||h)));
        const allow = ctx !== "cache" && allowed++ < MAX_TMDB_ITEMS;
        // Ctrl+R: a forced TMDB refresh is rate limited per title and per hour (and never passes a pause)
        const force = forceRefresh && (!allow || forceAllowed(item.url));
        let d;
        try {
          d = describe(item, iw, ih, force, allow, radius);
          d.rasters = exactRasters(d,Array.isArray(item.rasters)?item.rasters:[]);
        } catch {
          d = { ...displayFor(null, item), bgraPath: "", w, h, status: "loading", needsJob: true };
        }
        if (d.needsJob) {
          loading++;
          enqueueItem(item, iw, ih, force, allow, radius > 0);
        }
        delete d.needsJob;
        results[item.url] = d;
      }
      pumpQueue();
      sendJson(res, { pending: Math.max(loading, fgJobs.size), results });
    });
    return;
  }
  res.writeHead(404);
  res.end();
});

// The previous session's worker may still be shutting down: retry the port for 15 s before giving up.
let listenTries = 0;
server.on("error", (err) => {
  if (err && err.code === "EADDRINUSE") {
    if (++listenTries <= 6) { setTimeout(() => server.listen(PORT, HOST), 2500); return; }
    process.exit(0);
  }
  process.exit(1);
});

server.listen(PORT, HOST, () => {
  // Only the successful port owner may load/write/start the persistent download queue.
  downloads = new DownloadManager(DATA_DIR, { fixture: browseFixture });
  setInterval(() => downloads.tick(), 100);
  // no TMDB request at start-up: genre names are fetched with the first title search
  setTimeout(() => { try { runCleanup(); } catch {} }, CLEANUP_DELAY);
  setInterval(() => { try { runCleanup(); } catch {} }, CLEANUP_INTERVAL);
});

const forcedAt = new Map();
const forceTimes = [];
function forceAllowed(url) {
  const now = Date.now();
  if (pausedLeft() > 0) { tstats.forceLimited++; return false; }
  const last = forcedAt.get(url);
  if (last && now - last < FORCE_COOLDOWN) { tstats.forceLimited++; return false; }
  while (forceTimes.length > 0 && now - forceTimes[0] >= SEARCH_WINDOW) forceTimes.shift();
  if (forceTimes.length >= FORCE_PER_HOUR) { tstats.forceLimited++; return false; }
  forceTimes.push(now);
  forcedAt.set(url, now);
  return true;
}

// One worker per player session: it exits once that player has closed (closed=true in its heartbeat) or a newer
// player has started (a fresh heartbeat with another pid). A stale heartbeat alone (PC asleep) never ends it. The
// session limits above therefore really are per session, and a restarted player gets the current credentials.
// It also exits when the player process itself is gone (killed or crashed, so closed=true was never written): the
// session's player pid, or - if no heartbeat ever arrived - the process that started the worker, after 2 minutes.
let sessionPid = 0;
const startedAt = Date.now();
const launcherPid = process.ppid;
function pidGone(pid) {
  if (!pid) return false;
  try { process.kill(pid, 0); return false; } catch (e) { return !!e && e.code === "ESRCH"; } // EPERM: exists
}
let endingSession = false;
async function endSession() {
  if (endingSession) return;
  endingSession = true;
  try { saveIndexNow(); } catch {}
  try { await downloads?.close(); } catch {}
  process.exit(0);
}
setInterval(() => {
  let s;
  try { s = JSON.parse(fs.readFileSync(PLAYBACK_STATE, "utf8")); } catch { s = null; }
  if (!s || !s.pid) {
    if (!sessionPid && Date.now() - startedAt > 120000 && pidGone(launcherPid)) endSession();
    return;
  }
  const fresh = Date.now() - Number(s.at) < 120000;
  if (!sessionPid) {
    if (fresh && s.closed !== true) sessionPid = s.pid;
    else if (Date.now() - startedAt > 120000 && pidGone(launcherPid)) endSession();
    return;
  }
  if ((s.closed === true && s.pid === sessionPid) || (fresh && s.pid !== sessionPid) || pidGone(sessionPid)) endSession();
}, 5000).unref();
