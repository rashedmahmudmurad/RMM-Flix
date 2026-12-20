// The worker's local HTTP API must refuse cross-site / rebinding / non-JSON requests, and still answer the player.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import http from "node:http";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const worker = path.join(here, "..", "rmm-flix", "tmdb_worker.mjs");

function req(port, { method = "GET", p = "/health", headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const r = http.request({ host: "127.0.0.1", port, method, path: p, headers }, (res) => {
      res.resume(); res.on("end", () => resolve(res.statusCode));
    });
    r.on("error", reject);
    if (body) r.write(body);
    r.end();
  });
}

test("worker refuses browser-driven requests and answers the player", async (t) => {
  const port = 47900 + Math.floor(Math.random() * 90);
  const data = fs.mkdtempSync(path.join(os.tmpdir(), "dfx-guard-"));
  const child = spawn(process.execPath, [worker], {
    env: { ...process.env, DFX_PORT: String(port), DFX_DATA_DIR: data, LOCALAPPDATA: data, APPDATA: data, DFX_TEST_GUARD: "1" },
    stdio: "ignore",
  });
  t.after(() => { child.kill(); fs.rmSync(data, { recursive: true, force: true }); });
  let ok = 0;
  for (let i = 0; i < 40 && ok !== 200; i++) {
    try { ok = await req(port); } catch { await new Promise((r) => setTimeout(r, 150)); }
  }
  assert.equal(ok, 200, "worker did not start (health)");
  const json = { "Content-Type": "application/json" };
  assert.equal(await req(port, { headers: { Origin: "http://evil.example" } }), 403);
  assert.equal(await req(port, { headers: { "Sec-Fetch-Site": "cross-site" } }), 403);
  assert.equal(await req(port, { headers: { Host: "evil.example:80" } }), 403);
  assert.equal(await req(port, { method: "POST", p: "/resolve", headers: { "Content-Type": "text/plain" }, body: "{}" }), 403);
  assert.equal(await req(port, { method: "POST", p: "/resolve", headers: json, body: '{"items":[]}' }), 200);
  assert.equal(await req(port, { p: '/browse/categories', headers: { Origin: 'http://evil.example' } }), 403);
  assert.equal(await req(port, { method: 'POST', p: '/browse/list', headers: { 'Content-Type': 'text/plain' }, body: '{}' }), 403);
  const refused = await fetch(`http://127.0.0.1:${port}/browse/list`, {
    method: 'POST', headers: json, body: JSON.stringify({ url: 'http://example.invalid/folder/' }),
  }).then(r => r.json());
  assert.match(refused.error, /Invalid gateway folder/);
  assert.equal(await req(port, { method: 'POST', p: '/clipboard', headers: { ...json, Origin: 'http://evil.example' }, body: '{}' }), 403);
  assert.equal(await req(port, { method: 'POST', p: '/clipboard', headers: { 'Content-Type': 'text/plain' }, body: '{}' }), 403);
  const badClipboard = await fetch(`http://127.0.0.1:${port}/clipboard`, {
    method: 'POST', headers: json, body: JSON.stringify({ text: 'not a file URL' }),
  }).then(r => r.json());
  assert.match(badClipboard.error, /Invalid gateway file URL/);
});

test("TMDB switch off sends no TMDB requests even with stored credentials", async (t) => {
  let calls = 0;
  const fake = http.createServer((_request, response) => { calls++; response.writeHead(200, { "content-type": "application/json" }); response.end("{}"); });
  await new Promise((resolve) => fake.listen(0, "127.0.0.1", resolve));
  const port = 48000 + Math.floor(Math.random() * 90);
  const data = fs.mkdtempSync(path.join(os.tmpdir(), "dfx-tmdb-off-"));
  fs.writeFileSync(path.join(data, "config.json"), JSON.stringify({ tmdbEnabled: false, tmdbApiKey: "test-only" }));
  const child = spawn(process.execPath, [worker], {
    env: { ...process.env, DFX_PORT: String(port), DFX_DATA_DIR: data, LOCALAPPDATA: data, APPDATA: data,
      DFX_TEST_GUARD: "1", DFX_TMDB_API: `http://127.0.0.1:${fake.address().port}` }, stdio: "ignore",
  });
  t.after(() => { child.kill(); fake.close(); fs.rmSync(data, { recursive: true, force: true }); });
  let ok = 0;
  for (let i = 0; i < 40 && ok !== 200; i++) {
    try { ok = await req(port); } catch { await new Promise((resolve) => setTimeout(resolve, 150)); }
  }
  assert.equal(ok, 200);
  const headers = { "Content-Type": "application/json" };
  const url = "http://172.16.50.7/test/Movie.mkv";
  assert.equal(await req(port, { method: "POST", p: "/resolve", headers,
    body: JSON.stringify({ tmdb: "home", items: [{ url, title: "Movie", isMedia: true }] }) }), 200);
  assert.equal(await req(port, { method: "POST", p: "/details", headers, body: JSON.stringify({ urls: [url] }) }), 200);
  assert.equal(await req(port, { method: "POST", p: "/backdrop", headers, body: JSON.stringify({ url }) }), 200);
  await new Promise((resolve) => setTimeout(resolve, 1000));
  assert.equal(calls, 0);
});
