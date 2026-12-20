import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import http from "node:http";

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "rmm-downloads-"));
process.env.DFX_DATA_DIR = tmp;
process.env.DFX_CACHE_DIR = path.join(tmp, "cache");
process.env.DFX_TEST_GUARD = "1";
const { DownloadManager, allowedUrl, sanitizeFilename, safeDestination } = await import("../rmm-flix/downloads.mjs");

test("download URL, filename, and destination guards", () => {
  assert.equal(allowedUrl("http://172.16.50.7/movie.mkv"), true);
  assert.equal(allowedUrl("http://172.16.51.7/movie.mkv"), false);
  assert.equal(allowedUrl("file:///C:/secret.mkv"), false);
  assert.equal(allowedUrl("http://user:pass@172.16.50.7/movie.mkv"), false);
  assert.equal(sanitizeFilename("../CON:bad<>.mkv  "), "__CON_bad__.mkv");
  assert.equal(sanitizeFilename("CON.mkv"), "_CON.mkv");
  assert.equal(sanitizeFilename("বাংলা & ' É.mp4"), "বাংলা & ' É.mp4");
  assert.equal(sanitizeFilename("a".repeat(200) + ".mp4").length, 150);
  assert.equal(path.dirname(safeDestination(tmp, "../movie.mkv")), tmp);
  assert.equal(path.dirname(safeDestination(tmp, "C:\\Windows\\movie.mkv")), tmp);
});

test("long duplicate names still receive a unique suffix", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "rmm-long-name-"));
  try {
    const manager = new DownloadManager(path.join(dir, "state"));
    const name = "a".repeat(147) + ".mkv";
    const one = manager.enqueue({ url: "http://172.16.50.7/a.mkv", name, folder: dir });
    const two = manager.enqueue({ url: "http://172.16.50.7/a.mkv", name, folder: dir });
    const installer = manager.enqueue({ url: 'http://172.16.50.14/Software/Setup.exe', name: 'Setup.exe', folder: dir });
    assert.equal(installer.name, 'Setup.exe'); // saved as an inert download; never launched
    assert.notEqual(one.destination, two.destination);
    assert.match(two.name, / \(2\)\.mkv$/);
    assert.ok(two.name.length <= 150);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test("fake gateway supports download, pause, resume, cancel, and no overwrite", async () => {
  const payload = Buffer.alloc(1024 * 1024, 0x52);
  const server = http.createServer((req, res) => {
    const range = req.headers.range?.match(/^bytes=(\d+)-$/);
    const offset = range ? Number(range[1]) : 0;
    if (offset >= payload.length) { res.writeHead(416); return res.end(); }
    const headers = { "content-length": payload.length - offset, "accept-ranges": "bytes", "content-type": "video/x-matroska" };
    if (range) headers["content-range"] = `bytes ${offset}-${payload.length - 1}/${payload.length}`;
    res.writeHead(range ? 206 : 200, headers);
    if (req.method === "HEAD") return res.end();
    let position = offset;
    const timer = setInterval(() => {
      if (res.destroyed || position >= payload.length) { clearInterval(timer); if (!res.destroyed) res.end(); return; }
      const next = Math.min(position + 16384, payload.length);
      res.write(payload.subarray(position, next)); position = next;
    }, 20);
    res.on("close", () => clearInterval(timer));
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const url = `http://127.0.0.1:${server.address().port}/movie.mkv`;
  const manager = new DownloadManager(tmp, { fixture: true, curl: process.platform === "win32" ? "curl.exe" : "curl" });
  const timer = setInterval(() => manager.tick(), 50);
  const wait = async (condition) => {
    const end = Date.now() + 12000;
    while (Date.now() < end) { if (condition()) return; await new Promise((resolve) => setTimeout(resolve, 30)); }
    throw new Error("Download state timed out: " + JSON.stringify(manager.jobs.map((j) => [j.status, j.error, j.bytes])));
  };
  try {
    const first = manager.enqueue({ url, folder: tmp });
    await wait(() => first.status === "downloading" && first.bytes > 0);
    manager.action({ action: "pause", id: first.id });
    await wait(() => !manager.running.has(first.id));
    assert.equal(first.status, "paused");
    assert.ok(fs.statSync(first.destination + ".part").size > 0);
    manager.action({ action: "resume", id: first.id });
    await wait(() => first.status === "completed");
    assert.deepEqual(fs.readFileSync(first.destination), payload);
    const second = manager.enqueue({ url, folder: tmp });
    assert.notEqual(second.destination, first.destination);
    await wait(() => second.status === "downloading" && second.bytes > 0);
    manager.action({ action: "cancel", id: second.id });
    await wait(() => !manager.running.has(second.id));
    assert.equal(second.status, "cancelled");
    assert.equal(fs.existsSync(second.destination + ".part"), false);
    const restored = new DownloadManager(tmp, { fixture: true });
    assert.equal(restored.jobs.find((j) => j.id === first.id).status, "completed");
  } finally { clearInterval(timer); server.close(); fs.rmSync(tmp, { recursive: true, force: true }); }
});
