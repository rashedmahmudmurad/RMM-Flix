// Gateway browsing is independent of TMDB and never executes downloaded files.
import fs from 'node:fs/promises';
import path from 'node:path';
import { CACHE_DIR, TEST_GUARD, decodeEntities, safeDecode } from './dfx_paths.mjs';

// Match the existing indexer's mpv/FFmpeg media breadth, including audio files.
const VIDEO = /\.(mkv|mp4|avi|mov|webm|m4v|ts|m3u8|wmv|iso|flv|f4v|mpg|mpeg|mpe|m2v|vob|m2ts|mts|3gp|3g2|ogv|ogm|divx|xvid|asf|rm|rmvb|qt|mxf|wtv|dv|y4m|mp3|flac|m4a|aac|ogg|oga|opus|wav|wma|ac3|dts|mka|ape|wv|aiff)$/i;
const IMAGE = /\.(jpg|jpeg|png|webp|gif|bmp|avif)$/i;
const SUB = /\.(srt|ass|ssa|vtt|sub)$/i;
const PLAIN = /games|software|other\s*ftp/i;
const GROUPS = ['Movies', 'TV Series', 'Games', 'Software', 'Other FTP'];
export function allowedBrowseUrl(value, fixture = false) {
  try {
    const u = new URL(value);
    return u.protocol === 'http:' && !u.username && !u.password &&
      (/^172\.16\.50\.(?:[1-9]|[1-9]\d|1\d\d|2[0-4]\d|25[0-5])$/.test(u.hostname) ||
        (fixture && TEST_GUARD && u.hostname === '127.0.0.1'));
  } catch { return false; }
}
export function parseListing(base, html, fixture = false) {
  const out = [], seen = new Set();
  for (const a of html.matchAll(/<a\b[^>]*\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')[^>]*>([\s\S]*?)<\/a>/gi)) {
    const href = decodeEntities(a[1] ?? a[2]);
    if (!href || /^(?:[?#]|\.\.(?:\/|$))/.test(href)) continue;
    let u;
    try { u = new URL(href, base); } catch { continue; }
    if (!allowedBrowseUrl(u.href, fixture) || /\/(?:_h5ai|\.git)(?:\/|$)/i.test(u.pathname) || u.search || u.hash) continue;
    if (u.href === base || seen.has(u.href)) continue;
    // Directory pages may link to a server root, but never expose a parent as a child.
    if (new URL(base).origin === u.origin && new URL(base).pathname.startsWith(u.pathname) && u.pathname.endsWith('/')) continue;
    seen.add(u.href);
    const title = decodeEntities(a[3].replace(/<[^>]*>/g, '')).trim().replace(/\/$/, '') || safeDecode(u.pathname.split('/').filter(Boolean).pop() || u.hostname);
    const isDir = u.pathname.endsWith('/');
    const name = safeDecode(u.pathname);
    // Apache dates, when available. Missing dates stay unknown, never fabricated.
    const tail = html.slice(a.index + a[0].length, a.index + a[0].length + 160).split(/<a\b|\n/)[0];
    const date = tail.match(/\b(\d{4}-\d{2}-\d{2}(?:[ T]\d{2}:\d{2})?|\d{2}-[A-Za-z]{3}-\d{4}(?: \d{2}:\d{2})?)\b/);
    out.push({ title, url: u.href, isDir, isMedia: !isDir && VIDEO.test(name),
      isImg: !isDir && IMAGE.test(name), isSub: !isDir && SUB.test(name),
      kind: isDir ? 'D' : VIDEO.test(name) ? 'V' : IMAGE.test(name) ? 'I' : SUB.test(name) ? 'S' : 'F',
      folder: new URL(base).pathname, server: u.host, year: Number(title.match(/(?:19|20)\d{2}/)?.[0]) || 0,
      modified: date ? Date.parse(date[1]) || 0 : 0 });
  }
  return out;
}

export class GatewayBrowser {
  constructor({ portal = 'http://172.16.50.4/index.html', roots, cacheDir = path.join(CACHE_DIR, 'browse'), fixture = false, timeout = 5000 } = {}) {
    this.portal = portal;
    this.roots = roots || [7, 10, 12, 14].map(n => `http://172.16.50.${n}/`);
    this.cacheDir = cacheDir; this.fixture = fixture; this.timeout = timeout;
    this.cache = new Map(); this.pending = new Map();
  }
  async html(url) {
    for (let n = 0; n < 5; n++) {
      if (!allowedBrowseUrl(url, this.fixture)) throw new Error('URL is outside the gateway');
      const r = await fetch(url, { redirect: 'manual', signal: AbortSignal.timeout(this.timeout) });
      if (r.status >= 300 && r.status < 400) { await r.body?.cancel(); url = new URL(r.headers.get('location'), url).href; continue; }
      if (!r.ok) { await r.body?.cancel(); throw new Error(`Gateway HTTP ${r.status}`); }
      // Bound untrusted listing responses, including chunked bodies.
      const reader = r.body.getReader(), chunks = []; let size = 0;
      try {
        for (;;) { const { done, value } = await reader.read(); if (done) break;
          size += value.length; if (size > 16 * 1024 * 1024) throw new Error('Directory listing is too large'); chunks.push(value); }
      } finally { await reader.cancel(); }
      return Buffer.concat(chunks).toString('utf8');
    }
    throw new Error('Too many gateway redirects');
  }
  async directory(url) {
    if (!allowedBrowseUrl(url, this.fixture) || !new URL(url).pathname.endsWith('/')) throw new Error('Invalid gateway folder');
    const cached = this.cache.get(url);
    if (cached && Date.now() - cached.time < 300000) return cached.items;
    if (this.pending.has(url)) return this.pending.get(url);
    const job = this.html(url).then(html => {
      const items = parseListing(url, html, this.fixture);
      if (this.cache.size >= 128) this.cache.delete(this.cache.keys().next().value);
      this.cache.set(url, { items, time: Date.now() }); return items;
    }).finally(() => this.pending.delete(url));
    this.pending.set(url, job); return job;
  }
  async categories() {
    if (this.categoriesJob) return this.categoriesJob;
    this.categoriesJob = this.discover().finally(() => { this.categoriesJob = null; });
    return this.categoriesJob;
  }
  async discover() {
    let cached;
    try { cached = JSON.parse(await fs.readFile(path.join(this.cacheDir, 'categories.json'), 'utf8')); } catch {}
    if (cached && Date.now() - cached.time < 300000) return { ...cached, source: 'cache' };
    const links = []; let reached = false;
    try { links.push(...parseListing(this.portal, await this.html(this.portal), this.fixture)); reached = true; } catch {}
    const roots = [...new Set([...this.roots, ...links.map(x => new URL(x.url).origin + '/')])].slice(0, 16);
    await Promise.all(roots.map(async url => { try { links.push(...await this.directory(url)); reached = true; } catch {} }));
    if (!reached && cached) return { ...cached, source: 'stale-cache', warning: 'Gateway unavailable; showing saved categories' };
    const unique = new Map();
    for (const item of links) {
      if (!item.isDir) continue;
      const plain = PLAIN.test(item.title + ' ' + safeDecode(item.url));
      const group = /software/i.test(item.title) ? 'Software' : /games/i.test(item.title) ? 'Games' : /other\s*ftp/i.test(item.title) ? 'Other FTP' : /tv|series|cartoon|korean|wwe|awards/i.test(item.title) ? 'TV Series' : 'Movies';
      unique.set(item.url, { ...item, plain, group, presentation: 'folder' });
    }
    const items = [...unique.values()];
    const result = { time: Date.now(), groups: GROUPS, items, source: reached ? 'gateway' : 'fallback', roots };
    if (reached) { await fs.mkdir(this.cacheDir, { recursive: true }); await fs.writeFile(path.join(this.cacheDir, 'categories.json'), JSON.stringify(result)); }
    if (!items.length) result.items = this.roots.map(url => ({ title: `Server ${new URL(url).hostname}`, url, isDir: true, presentation: 'folder', group: 'Movies' }));
    return result;
  }
  async list({ url, group, sort = 'newest', filter = '', page = 1, limit = 24, plain = false } = {}) {
    plain = plain === true || PLAIN.test(safeDecode(String(url)));
    const categories = url ? null : await this.categories();
    const raw = categories ? categories.items.filter(x => !group || x.group === group) : await this.directory(url);
    let all = raw.filter(x => plain || !x.isImg);
    const query = String(filter).toLocaleLowerCase().slice(0, 200);
    if (query) all = all.filter(x => x.title.toLocaleLowerCase().includes(query));
    all = [...all].sort((a, b) => (Number(b.isDir) - Number(a.isDir)) ||
      (sort === 'year' ? b.year - a.year : sort === 'newest' ? b.modified - a.modified : 0) || a.title.localeCompare(b.title, undefined, { numeric: true }));
    limit = Math.max(1, Math.min(48, Math.floor(Number(limit)) || 24));
    const pages = Math.max(1, Math.ceil(all.length / limit)); page = Math.max(1, Math.min(pages, Math.floor(Number(page)) || 1));
    const entries = all.slice((page - 1) * limit, page * limit).map(x => ({ ...x, plain: plain || x.plain === true,
      isFile: !x.isDir && !x.isMedia && !x.isSub, presentation: x.isDir ? 'folder' : 'file' }));
    // Inspect only this page, at most four requests at once, never recursively crawl a whole library.
    let next = 0;
    await Promise.all(Array.from({ length: 4 }, async () => {
      while (next < entries.length) {
        const item = entries[next++]; if (!item.isDir) continue;
        try {
          const child = await this.directory(item.url);
          item.count = child.length;
          const video = child.find(x => x.isMedia), picture = child.find(x => x.isImg);
          if (!item.plain && video && picture && !child.some(x => x.isDir)) {
            item.presentation = 'poster'; item.picture = picture.url; item.playUrl = video.url;
          }
          if (!item.plain && /^(?:season\s*\d+|s\d+)$/i.test(item.title)) {
            item.season = item.title;
            item.episodes = child.filter(x => x.isMedia).map(x => ({ title: x.title, url: x.url }));
          }
        } catch { item.count = null; item.unavailable = true; }
      }
    }));
    return { url, entries, total: all.length, page, pages, limit, sort, filter: String(filter).slice(0, 200), plain,
      warning: categories?.warning,
      seasons: entries.filter(x => x.season).map(x => ({ title: x.title, url: x.url })) };
  }
}
