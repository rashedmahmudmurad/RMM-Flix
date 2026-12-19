// Shared paths + per-user configuration for the RMM Flix helper workers.
// The packaged launcher sets DFX_DATA_DIR / DFX_CACHE_DIR (portable mode points
// them at <app>\data). Without them (development) the original locations are used.
// No gateway address is built in: it comes from config.json, written by the launcher's first-run setup.
// TMDB credentials: the user's own from config.json, else DFX_TMDB_READ_TOKEN / DFX_TMDB_API_KEY, which the
// packaged launcher sets from its built-in credentials (environment only; never logged or written to disk).
import fs from "node:fs";
import path from "node:path";
import os from "node:os";

const envDir = (k) => String(process.env[k] || "").trim();

export const DATA_DIR = envDir("DFX_DATA_DIR") || path.join(process.env.LOCALAPPDATA || os.tmpdir(), "RMMFlix");
export const CACHE_DIR = envDir("DFX_CACHE_DIR") || path.join(os.tmpdir(), "rmmflix_cache");
export const CONFIG_PATH = path.join(DATA_DIR, "config.json");
export const PACKAGED = !!process.env.DFX_PACKAGED;

// Test isolation: test-only builds and the fixture tests set DFX_TEST_GUARD=1. Every helper then refuses to start
// when its data or cache folder is (inside) a real installed data folder: %LOCALAPPDATA%\RMMFlix, or either previous
// product folder (OrbitPlayer / SamOnlineMPV) or a staging copy. The -Test folders are isolated test data.
export const TEST_GUARD = process.env.DFX_TEST_GUARD === "1";
const REAL_DATA_RE = /^(rmmflix|orbitplayer|samonlinempv)(?!-test)/;
export function isRealUserData(dir) {
  const la = String(process.env.LOCALAPPDATA || "").trim();
  if (!la || !dir) return false;
  const base = path.resolve(la).toLowerCase() + path.sep;
  const full = path.resolve(dir).toLowerCase() + path.sep;
  if (!full.startsWith(base)) return false;
  return REAL_DATA_RE.test(full.slice(base.length).split(path.sep)[0]);
}
if (TEST_GUARD && (isRealUserData(DATA_DIR) || isRealUserData(CACHE_DIR))) {
  console.error(`TEST GUARD: refusing to use the real data folder (${DATA_DIR} / ${CACHE_DIR})`);
  process.exit(86);
}

// ---- per-gateway index and homepage folders ----
// cache\indexes\<gateway-key>\  search_index.tsv, index_meta.json, search_index.tsv.bak (indexer_tsv.mjs)
// home\<gateway-key>\            homepage data and its scan cache (home_builder.mjs)
// The key comes from the gateway URL by plain text rules (no hashing) so dhakaflix.lua (gateway_key) computes the
// same value: lower case; scheme dropped ("https_" prefix for https); every run of characters other than a-z 0-9 . -
// becomes "_"; leading/trailing . _ - trimmed; at most 80 characters. http://192.168.1.10/ -> 192.168.1.10
// An index is only used for the exact gateway URL recorded in its own index_meta.json.
export function gatewayKey(url) {
  const m = String(url || "").trim().toLowerCase().match(/^(https?):\/\/(.+)$/);
  if (!m) return "";
  let key = (m[1] === "https" ? "https_" : "") + m[2].replace(/[^a-z0-9.-]+/g, "_");
  key = key.replace(/^[._-]+/, "").replace(/[._-]+$/, "");
  return key.slice(0, 80).replace(/[._-]+$/, "");
}
export const INDEXES_DIR = path.join(CACHE_DIR, "indexes");
export const HOME_ROOT = path.join(DATA_DIR, "home");
// 0.1.0 kept one index directly in the cache folder; indexer_tsv.mjs migrates it into its gateway folder
export const LEGACY_TSV = path.join(CACHE_DIR, "search_index.tsv");
export const LEGACY_META = path.join(CACHE_DIR, "index_meta.json");
// Written by the player script while a video plays; the indexer pauses its refresh meanwhile.
export const PLAYBACK_STATE = path.join(CACHE_DIR, "playback_state.json");
export function indexPaths(gatewayUrl) {
  const key = gatewayKey(gatewayUrl);
  const dir = path.join(INDEXES_DIR, key || "_none");
  const tsv = path.join(dir, "search_index.tsv");
  return { key, dir, tsv, meta: path.join(dir, "index_meta.json"), bak: tsv + ".bak", lock: path.join(dir, "indexer.lock") };
}
export function homeDir(gatewayUrl) {
  return envDir("DFX_HOME_DIR") || path.join(HOME_ROOT, gatewayKey(gatewayUrl) || "_none");
}

// ---- gateway address rules (keep in sync with UserConfig.NormalizeUrl in RMMFlixLauncher.cs and the GATEWAY_URL block
// at the top of dhakaflix.lua; all three must give the same string, because the index of a gateway is only used for
// the exact URL recorded in its index_meta.json) ----
// A gateway is the folder URL of an h5ai / directory-listing server. People paste the address of its landing page,
// e.g. https://media.example/index.html: the query, fragment and trailing index/default file (html, htm, php, asp,
// aspx) are dropped so the gateway is https://media.example/ . A scheme-less address gets http:// . Only text is
// trimmed; the host is not rewritten here (the launcher saves it in canonical form). Not http(s) or invalid: "".
const INDEX_FILE_RE = /^(index|default)\.(html?|php|aspx?)$/i;
export function normalizeGatewayUrl(raw) {
  let s = String(raw ?? "").trim();
  if (!s) return "";
  if (!s.includes("://")) s = "http://" + s;
  try {
    const u = new URL(s);
    if ((u.protocol !== "http:" && u.protocol !== "https:") || !u.hostname) return "";
  } catch { return ""; }
  s = s.replace(/[?#].*$/, "");
  const pathStart = s.indexOf("/", s.indexOf("://") + 3);   // -1 when the address has no path
  const cut = s.lastIndexOf("/");
  if (pathStart >= 0 && INDEX_FILE_RE.test(s.slice(cut + 1))) s = s.slice(0, cut + 1);
  return s.endsWith("/") ? s : s + "/";
}

// config.json: "gatewayUrl" is the ACTIVE gateway (what the player, the launcher and every worker use); "gateways" is
// the user's saved list [{ name, url }] (or plain URL strings) that Settings offers to switch between.
export function parseGateways(list, active) {
  const out = [];
  const seen = new Set();
  const add = (name, url) => {
    const u = normalizeGatewayUrl(url);
    if (!u || seen.has(u.toLowerCase())) return;
    seen.add(u.toLowerCase());
    out.push({ name: String(name || "").trim() || new URL(u).host, url: u });
  };
  if (Array.isArray(list)) {
    for (const g of list) {
      if (typeof g === "string") add("", g);
      else if (g && typeof g === "object") add(g.name, g.url);
    }
  }
  if (active) add("", active);   // the active gateway is always part of the list
  return out;
}

export function loadConfig() {
  let c = {};
  try {
    c = JSON.parse(fs.readFileSync(CONFIG_PATH, "utf8").replace(/^\uFEFF/, "")) || {};
  } catch {
    c = {};
  }
  const gatewayUrl = normalizeGatewayUrl(c.gatewayUrl);
  return {
    gatewayUrl,
    gateways: parseGateways(c.gateways, gatewayUrl),
    tmdbReadToken: String(c.tmdbReadToken || "").trim() || envDir("DFX_TMDB_READ_TOKEN"),
    tmdbApiKey: String(c.tmdbApiKey || "").trim() || envDir("DFX_TMDB_API_KEY"),
    // "folder" (default): the picture inside the media folder is the card art; TMDB only when a folder has none.
    // "tmdb": TMDB poster first, the folder picture as the fallback (the original behaviour).
    posterSource: String(c.posterSource || "").trim().toLowerCase() === "tmdb" ? "tmdb" : "folder",
    serverHosts: Array.isArray(c.serverHosts) ? c.serverHosts.map((h) => String(h).trim().toLowerCase()).filter(Boolean) : [],
  };
}

// ---- text helpers for names taken from a gateway's HTML listing ----
// decodeURIComponent throws on a stray "%" (a file called "100%.mkv" in an unencoded href); one such link must never
// abort a whole index refresh.
export function safeDecode(s) {
  const t = String(s ?? "");
  try { return decodeURIComponent(t); } catch { return t; }
}
const ENTITIES = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " " };
// Listing servers (nginx/Apache autoindex) HTML-escape file names: "Tom &amp; Jerry". Decode the common entities.
export function decodeEntities(s) {
  return String(s ?? "").replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, (m, e) => {
    if (e[0] === "#") {
      const n = e[1] === "x" || e[1] === "X" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
      return Number.isFinite(n) && n > 0 && n <= 0x10ffff ? String.fromCodePoint(n) : m;
    }
    const v = ENTITIES[e.toLowerCase()];
    return v === undefined ? m : v;
  });
}
