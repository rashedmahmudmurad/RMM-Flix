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
});
