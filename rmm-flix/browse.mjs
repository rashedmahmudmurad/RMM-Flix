// Gateway browsing is independent of TMDB and never executes downloaded files.
import fs from 'node:fs/promises';
import path from 'node:path';
import { CACHE_DIR, TEST_GUARD, decodeEntities, safeDecode } from './dfx_paths.mjs';

const VIDEO = /\.(mkv|mp4|avi|mov|webm|m4v|ts|m3u8|wmv|iso|flv|f4v|mpg|mpeg|mpe|m2v|vob|m2ts|mts|3gp|3g2|ogv|ogm|divx|xvid|asf|rm|rmvb|qt|mxf|wtv|dv|y4m)$/i;
const IMAGE = /\.(jpe?g|png|webp|gif|bmp|avif|tiff?|heic|ico|svg)$/i;
const SUB = /\.(srt|ass|ssa|vtt|sub)$/i;
const PLAIN = /games|software|other\s*ftp/i;
const GROUPS = ['Movies', 'TV Series', 'Games', 'Software', 'Other FTP'];
// Last verified portal dropdowns. Keep labels independent from directory names.
const PORTAL_FALLBACK = [
  ['Movies', 7, 'English Movies', 'English%20Movies'],
  ['Movies', 14, 'English Movies -1080p', 'English%20Movies%20%281080p%29'],
  ['Movies', 14, 'Hindi Movies', 'Hindi%20Movies'],
  ['Movies', 14, 'South Indian Movies', 'SOUTH%20INDIAN%20MOVIES/South%20Movies'],
  ['Movies', 14, 'South-Movie Hindi Dubbed', 'SOUTH%20INDIAN%20MOVIES/Hindi%20Dubbed'],
  ['Movies', 7, 'Kolkata Bangla Movies', 'Kolkata%20Bangla%20Movies'],
  ['Movies', 14, 'Animation Movies', 'Animation%20Movies'],
  ['Movies', 14, 'Animation Movies -1080p', 'Animation%20Movies%20%281080p%29'],
  ['Movies', 7, 'Foreign Language Movies', 'Foreign%20Language%20Movies'],
  ['Movies', 14, 'IMDb Top-250 Movies', 'IMDb%20Top-250%20Movies'],
  ['Movies', 7, '3D Movies', '3D%20Movies'],
  ['TV Series', 12, 'TV & WEB Series', 'TV-WEB-Series'],
  ['TV Series', 14, 'KOREAN TV & WEB Series', 'KOREAN%20TV%20%26%20WEB%20Series'],
  ['TV Series', 10, 'Cartoon TV Series', 'Anime%20%26%20Cartoon%20TV%20Series'],
  ['TV Series', 10, 'Documentary', 'Documentary'],
  ['TV Series', 10, 'WWE & AEW Wrestling', 'WWE%20%26%20AEW%20Wrestling'],
  ['TV Series', 10, 'Award & TV Shows', 'Awards%20%26%20TV%20Shows'],
  ['Games', 8, 'PC Games', 'PC%20Games'],
  ['Games', 8, 'Android Games', 'Android%20Games'],
  ['Games', 8, 'Console Games', 'Console%20Games'],
  ['Software', 8, 'Software', 'Software'],
  ['Software', 10, 'Tutorials & Training', 'Tutorial/'],
];
function menuItem(group, title, url) {
  return {group, title, url, isDir: true, menuEntry: true, plain: PLAIN.test(group), presentation: 'folder'};
}
export function portalMenu(base, html, fixture = false) {
  const nav = html.match(/<nav\b[^>]*>([\s\S]*?)<\/nav>/i)?.[1] || '';
  const items = [], groups = [];
  const dropdown = /<a\b[^>]*class=["'][^"']*dropdown-toggle[^"']*["'][^>]*>([\s\S]*?)<\/a>\s*<ul\b[^>]*>([\s\S]*?)<\/ul>/gi;
  for (const [, label, body] of nav.matchAll(dropdown)) {
    const group = decodeEntities(label.replace(/<[^>]+>/g, '')).trim();
    if (!GROUPS.includes(group)) continue;
    groups.push(group);
    for (const entry of parseListing(base, body, fixture)) {
      if (entry.isDir) items.push(menuItem(group, entry.title, entry.url));
    }
  }
  return groups.length === GROUPS.length && items.length ? items : null;
}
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
    if (cached?.version !== 2) cached = null;
    if (cached && Date.now() - cached.time < 300000) return { ...cached, source: 'cache' };
    const links = []; let reached = false;
    try {
      const html = await this.html(this.portal);
      const menu = portalMenu(this.portal, html, this.fixture);
      if (menu) {
        const result = {version: 2, time: Date.now(), groups: GROUPS, items: menu, source: 'portal-menu', roots: this.roots};
        await fs.mkdir(this.cacheDir, {recursive:true});
        await fs.writeFile(path.join(this.cacheDir, 'categories.json'), JSON.stringify(result));
        return result;
      }
      links.push(...parseListing(this.portal, html, this.fixture)); reached = true;
    } catch {}
    if (!this.fixture && this.portal === 'http://172.16.50.4/index.html') {
      if (cached?.source === 'portal-menu') return {...cached, source:'stale-cache'};
      const items = PORTAL_FALLBACK.map(([group, host, title, dir]) =>
        menuItem(group,title,`http://172.16.50.${host}/DHAKA-FLIX-${host}/${dir.replace(/\/$/,'')}/`));
      return {version:2,time:Date.now(),groups:GROUPS,items,source:'fallback',roots:this.roots};
    }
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
    const result = { version: 2, time: Date.now(), groups: GROUPS, items, source: reached ? 'gateway' : 'fallback', roots };
    if (reached) { await fs.mkdir(this.cacheDir, { recursive: true }); await fs.writeFile(path.join(this.cacheDir, 'categories.json'), JSON.stringify(result)); }
    if (!items.length) result.items = this.roots.map(url => ({ title: `Server ${new URL(url).hostname}`, url, isDir: true, presentation: 'folder', group: 'Movies' }));
    return result;
  }
  async list({ url, group, sort = 'az', filter = '', page = 1, limit = 24, plain = false } = {}) {
    plain = plain === true || PLAIN.test(safeDecode(String(url)));
    const categories = url ? null : await this.categories();
    const raw = categories ? categories.items.filter(x => !group || x.group === group) : await this.directory(url);
    const visible = (entry, plainFolder) => entry.isDir || (plainFolder ? !entry.isImg : entry.isMedia);
    let all = raw.filter(x => visible(x, plain));
    const query = String(filter).toLocaleLowerCase().slice(0, 200);
    if (query) all = all.filter(x => x.title.toLocaleLowerCase().includes(query));
    if (!(categories && sort === 'newest' && categories.source !== 'gateway')) all = [...all].sort((a, b) =>
      (sort === 'year' ? (Number(b.isDir) - Number(a.isDir)) || b.year - a.year : sort === 'newest' ? (Number(b.isDir) - Number(a.isDir)) || b.modified - a.modified : 0) ||
      a.title.localeCompare(b.title, undefined, { numeric: true }));
    // Folder results are delivered in virtual-scroll chunks: the UI appends the
    // next batch on the Next button/near-bottom wheel, without numbered pages.
    limit = Math.max(1, Math.min(48, Math.floor(Number(limit)) || 24));
    const pages = Math.max(1, Math.ceil(all.length / limit));
    page = Math.max(1, Math.min(pages, Math.floor(Number(page)) || 1));
    const entries = all.slice((page - 1) * limit, page * limit).map(x => ({ ...x, plain: plain || x.plain === true,
      isFile: !x.isDir && !x.isMedia && !x.isSub, presentation: x.isDir ? 'folder' : 'file' }));
    // Inspect only this page, at most four requests at once, never recursively crawl a whole library.
    let next = 0;
    await Promise.all(Array.from({ length: 4 }, async () => {
      while (next < entries.length) {
        const item = entries[next++]; if (!item.isDir || item.menuEntry) continue;
        try {
          const child = await this.directory(item.url);
          item.count = child.filter(entry => visible(entry, item.plain)).length;
          const picture = child.find(x => x.isImg);
          let video = child.find(x => x.isMedia);
          if (!item.plain && picture && !video) {
            const season = child.find(x => x.isDir);
            if (season) {
              const episodes = await this.directory(season.url);
              video = episodes.find(x => x.isMedia);
              if (video) item.episodes = episodes.filter(x => x.isMedia).map(x => ({title:x.title,url:x.url}));
            }
          }
          if (!item.plain && picture) {
            item.presentation = 'poster'; item.picture = picture.url; item.playUrl = video?.url || null;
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
