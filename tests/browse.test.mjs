import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';

process.env.DFX_TEST_GUARD = '1';
const tmp = await fs.mkdtemp(path.join(os.tmpdir(), 'rmm-browse-test-'));
process.env.DFX_DATA_DIR = path.join(tmp, 'data');
process.env.DFX_CACHE_DIR = path.join(tmp, 'cache');
const { GatewayBrowser, parseListing, allowedBrowseUrl } = await import('../rmm-flix/browse.mjs');
const anchor = (href, title = href) => `<a href="${href}">${title}</a>`;

test('directory parser preserves symbols and double spaces, rejects external/parent links', () => {
  const root = 'http://172.16.50.7/Movies/';
  const name = '★ ♥ ♦  Bangla & É';
  const rows = parseListing(root, anchor(encodeURIComponent(name) + '/', name) +
    anchor('../', 'Parent') + anchor('http://evil.invalid/x/', 'Outside') + anchor('?sort=n', 'Sort') + anchor('/_h5ai/', 'UI'));
  assert.equal(rows.length, 1);
  assert.equal(rows[0].title, name);
  assert.equal(decodeURIComponent(new URL(rows[0].url).pathname), `/Movies/${name}/`);
  assert.equal(allowedBrowseUrl('http://user:password@172.16.50.7/a/'), false);
  assert.equal(allowedBrowseUrl('https://172.16.50.7/a/'), false);
  assert.equal(allowedBrowseUrl('http://172.16.50.999/a/'), false);
});

test('portal + four servers: categories, posters, buckets, seasons, plain files, pagination and cache', async () => {
  const servers = [], roots = []; let requests = 0;
  const listing = new Map([
    ['/Mixed/', anchor('Cover.tiff') + anchor('notes.nfo') + anchor('captions.srt') + anchor('music.mp3') + anchor('Movie.mp4') + anchor('Extras/')],
    ['/', anchor('English%20Movies/', 'English Movies') + anchor('Korean%20TV/', 'Korean TV') + anchor('Games/', 'Games') + anchor('Software/', 'Software') + anchor('Documentaries/', 'Documentaries')],
    ['/English%20Movies/', anchor('(2026)/', '(2026)')],
    ['/English%20Movies/(2026)/', anchor(encodeURIComponent('★ ♥ ♦  Film') + '/', '★ ♥ ♦  Film')],
    ['/English%20Movies/(2026)/' + encodeURIComponent('★ ♥ ♦  Film') + '/', anchor('random-cover-247.jpg', 'random-cover-247.jpg') + anchor('Film%20%26%20%C3%89.mp4', 'Film & É.mp4')],
    ['/Korean%20TV/', anchor('TV%20Series%20A-L/', 'TV Series A-L')],
    ['/Korean%20TV/TV%20Series%20A-L/', anchor('Show/', 'Show')],
    ['/Korean%20TV/TV%20Series%20A-L/Show/', anchor('Season%201/', 'Season 1') + anchor('Season%202/', 'Season 2')],
    ['/Korean%20TV/TV%20Series%20A-L/Show/Season%201/', anchor('S01E01.mp4') + anchor('S01E02.mp4')],
    ['/Korean%20TV/TV%20Series%20A-L/Show/Season%202/', anchor('S02E01.mp4')],
    ['/Games/', anchor('Game.zip', 'Game.zip') + anchor('Setup.exe', 'Setup.exe')],
    ['/Software/', anchor('Installer.msi', 'Installer.msi') + anchor('Fake-video.mp4', 'Fake-video.mp4')],
    ['/Sort/', anchor('Old%202021.mp4', 'Old 2021.mp4') + ' 2025-01-01 12:00\n' +
      anchor('New%202026.mp4', 'New 2026.mp4') + ' 2026-12-01 12:00\n' + anchor('Alpha.mp4', 'Alpha.mp4')],
    ['/Documentaries/', Array.from({ length: 5000 }, (_, i) => anchor(`Film%20${i}/`, `Film ${i}`)).join('\n')],
  ]);
  for (let i = 0; i < 4; i++) {
    const server = http.createServer((req, res) => {
      requests++;
      if (req.url === '/index.html') return res.end(roots.map((url, j) => anchor(url, ['Movies', 'TV Series', 'Games', 'Other FTP'][j])).join(''));
      if (req.url === '/redirect/') { res.writeHead(302, { Location: 'http://example.invalid/secret/' }); return res.end(); }
      res.setHeader('Content-Type', 'text/html; charset=utf-8');
      res.end(listing.get(req.url) || anchor('movie.mp4', 'movie.mp4'));
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    servers.push(server); roots.push(`http://127.0.0.1:${server.address().port}/`);
  }
  const browser = new GatewayBrowser({ roots, portal: roots[0] + 'index.html', fixture: true, cacheDir: path.join(tmp, 'categories'), timeout: 250 });
  try {
    const categories = await browser.categories();
    assert.deepEqual(categories.groups, ['Movies', 'TV Series', 'Games', 'Software', 'Other FTP']);
    for (const root of roots) assert.ok(categories.items.some(x => x.url === root + 'English%20Movies/'));
    assert.ok(categories.items.some(x => x.title === 'Documentaries'));
    assert.equal((await browser.categories()).source, 'cache');
    const categoryPage = await browser.list({ group: 'Movies', limit: 2 });
    assert.equal(categoryPage.entries.length, 2);
    assert.ok(categoryPage.entries.every(x => Number.isInteger(x.count)));
    const year = await browser.list({ url: roots[0] + 'English%20Movies/' });
    const mixed = await browser.list({ url: roots[0] + 'Mixed/' });
    assert.deepEqual(mixed.entries.map(e => e.title), ['Extras', 'Movie.mp4']);
    assert.equal(mixed.total, 2);
    assert.ok((await browser.directory(roots[0] + 'Mixed/')).some(e => e.isSub), 'subtitles still available to the chooser');
    assert.equal(year.entries[0].title, '(2026)');
    assert.equal(year.entries[0].count, 1);
    const films = await browser.list({ url: roots[0] + 'English%20Movies/(2026)/' });
    assert.equal(films.entries[0].presentation, 'poster');
    assert.match(films.entries[0].picture, /random-cover-247.jpg$/);
    assert.match(films.entries[0].playUrl, /Film%20%26%20%C3%89.mp4$/);
    const seasons = await browser.list({ url: roots[0] + 'Korean%20TV/TV%20Series%20A-L/Show/' });
    assert.deepEqual(seasons.seasons.map(x => x.title), ['Season 1', 'Season 2']);
    assert.equal(seasons.entries[0].episodes.length, 2);
    const eps = await browser.list({ url: seasons.entries[0].url });
    assert.ok(eps.entries.every(x => x.isMedia));
    const games = await browser.list({ url: roots[0] + 'Games/' });
    assert.ok(games.plain);
    assert.equal(games.entries.length, 2);
    assert.ok(games.entries.every(x => x.presentation === 'file' && x.plain));
    const software = await browser.list({ url: roots[0] + 'Software/' });
    assert.ok(software.entries.every(x => x.plain));
    assert.equal((await browser.list({ url: roots[0] + 'Sort/', sort: 'az' })).entries[0].title, 'Alpha.mp4');
    assert.equal((await browser.list({ url: roots[0] + 'Sort/', sort: 'newest' })).entries[0].title, 'New 2026.mp4');
    assert.equal((await browser.list({ url: roots[0] + 'Sort/', sort: 'year' })).entries[0].title, 'New 2026.mp4');
    const before = requests;
    const large = await browser.list({ url: roots[0] + 'Documentaries/', page: 2, limit: 12, sort: 'az' });
    assert.equal(large.total, 5000); assert.equal(large.entries.length, 12); assert.equal(large.pages, 417);
    assert.equal(large.entries[0].title, 'Film 12');
    assert.ok(requests - before <= 13, 'must not crawl thousands of children');
    const filtered = await browser.list({ url: roots[0] + 'Documentaries/', filter: 'Film 4999', sort: 'year' });
    assert.equal(filtered.total, 1);
    assert.equal(filtered.entries[0].title, 'Film 4999');
    await assert.rejects(browser.list({ url: roots[0] + 'redirect/' }), /outside the gateway/);
    for (const server of servers) { server.closeAllConnections(); await new Promise(resolve => server.close(resolve)); }
    const saved = JSON.parse(await fs.readFile(path.join(tmp, 'categories/categories.json'), 'utf8'));
    saved.time = 0; await fs.writeFile(path.join(tmp, 'categories/categories.json'), JSON.stringify(saved));
    const offline = new GatewayBrowser({ roots, portal: roots[0] + 'index.html', fixture: true, cacheDir: path.join(tmp, 'categories'), timeout: 100 });
    assert.equal((await offline.categories()).source, 'stale-cache');
    const fallback = new GatewayBrowser({ roots, portal: roots[0] + 'index.html', fixture: true, cacheDir: path.join(tmp, 'missing'), timeout: 100 });
    const defaults = await fallback.categories();
    assert.equal(defaults.source, 'fallback'); assert.equal(defaults.items.length, 4);
  } finally {
    for (const server of servers) { server.closeAllConnections(); server.close(); }
    await fs.rm(tmp, { recursive: true, force: true });
  }
});
