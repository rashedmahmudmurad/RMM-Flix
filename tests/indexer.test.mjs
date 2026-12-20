// End-to-end: runs the real indexer against a fake gateway shaped like the DhakaFlix network
// (portal page -> h5ai servers -> movie folders with one video + one jpg; series folders with seasons + jpgs).
import test from "node:test";
import assert from "node:assert/strict";
import http from "node:http";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const indexer = path.join(here, "..", "rmm-flix", "indexer_tsv.mjs");
const page = (links) => `<!doctype html><title>x</title><table>${links.map(([h, l]) => `<tr><td><a href="${h}">${l}</a></td></tr>`).join("")}</table>`;

const routes = {
  "/": page([["index.html", "Dhaka"], ["/DHAKA-FLIX-7/English%20Movies/", "English Movies"], ["/DHAKA-FLIX-12/TV-WEB-Series/", "TV &amp; WEB Series"], ["http://8.8.8.8/x/", "outside"]]),
  "/DHAKA-FLIX-7/English%20Movies/": page([["/DHAKA-FLIX-7/English%20Movies/(2010)/", "(2010)"]]),
  "/DHAKA-FLIX-7/English%20Movies/(2010)/": page([["/DHAKA-FLIX-7/English%20Movies/(2010)/Black%20Swan%20(2010)%20720p/", "Black Swan (2010) 720p"]]),
  "/DHAKA-FLIX-7/English%20Movies/(2010)/Black%20Swan%20(2010)%20720p/": page([
    ["Black.Swan.720p.x264.BrRip.YIFY.mkv", "Black.Swan.720p.x264.BrRip.YIFY.mkv"], ["black_swan_xlg.jpg", "black_swan_xlg.jpg"],
    ["Old.Clip.rmvb", "Old.Clip.rmvb"], ["Phone.3gp", "Phone.3gp"], ["Track.opus", "Track.opus"]]),
  "/DHAKA-FLIX-12/TV-WEB-Series/": page([["/DHAKA-FLIX-12/TV-WEB-Series/A%20Discovery%20of%20Witches%20(TV%20Series%202018%E2%80%932022)%201080p/", "A Discovery of Witches (TV Series 2018–2022) 1080p"]]),
  "/DHAKA-FLIX-12/TV-WEB-Series/A%20Discovery%20of%20Witches%20(TV%20Series%202018%E2%80%932022)%201080p/": page([
    ["Season%201/", "Season 1"], ["a_Ai_.jpg", "a_Ai_.jpg"], ["a_Vi_.jpg", "a_Vi_.jpg"]]),
  "/DHAKA-FLIX-12/TV-WEB-Series/A%20Discovery%20of%20Witches%20(TV%20Series%202018%E2%80%932022)%201080p/Season%201/": page([["S01E01.1080p.mkv", "S01E01.1080p.mkv"]]),
};

test("indexer builds the catalog from a portal address ending in /index.html", async () => {
  const server = http.createServer((req, res) => {
    const key = req.url.split("?")[0];
    const body = routes[key] ?? (key === "/index.html" ? routes["/"] : null);
    if (body == null) { res.writeHead(404); return res.end(); }
    res.writeHead(200, { "content-type": "text/html" }); res.end(body);
  });
  // Windows can assign a fetch-blocked port (observed: 2049). Verify the
  // fixture's transport before launching an indexer that intentionally catches fetch errors.
  for (;;) {
    await new Promise((r) => server.listen(0, "127.0.0.1", r));
    try {
      const response = await fetch(`http://127.0.0.1:${server.address().port}/`);
      await response.body.cancel();
      break;
    } catch (error) {
      server.closeAllConnections();
      await new Promise(resolve => server.close(resolve));
      if (error.cause?.message !== 'bad port') throw error;
    }
  }
  const port = server.address().port;
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "dfx-idx-"));
  fs.mkdirSync(path.join(tmp, "data")); fs.mkdirSync(path.join(tmp, "cache"));
  fs.writeFileSync(path.join(tmp, "data", "config.json"), JSON.stringify({ gatewayUrl: `http://127.0.0.1:${port}/index.html` }));
  try {
    const r = await new Promise((resolve) => {
      const p = spawn(process.execPath, [indexer, "--once"], {
        env: { PATH: process.env.PATH, DFX_DATA_DIR: path.join(tmp, "data"), DFX_CACHE_DIR: path.join(tmp, "cache"), DFX_INDEX_STANDALONE: "1", DFX_TEST_GUARD: "1", RMM_FIXTURE_GATEWAY_URL: `http://127.0.0.1:${port}/index.html` },
      });
      let stderr = "";
      p.stderr.on("data", (d) => { stderr += d; });
      p.stdout.resume();
      const t = setTimeout(() => p.kill(), 60000);
      p.on("close", (status) => { clearTimeout(t); resolve({ status, stderr }); });
    });
    assert.equal(r.status, 0, r.stderr);
    const idx = path.join(tmp, "cache", "indexes", `127.0.0.1_${port}`, "search_index.tsv");
    const rows = fs.readFileSync(idx, "utf8").split("\n").filter(Boolean).map((l) => l.split("\t"));
    const urls = rows.map((c) => c[5]);
    const has = (suffix) => urls.some((u) => u.endsWith(suffix));
    const kind = (suffix) => rows.find((c) => c[5].endsWith(suffix))?.[0];
    assert.equal(kind("Black.Swan.720p.x264.BrRip.YIFY.mkv"), "V");
    assert.equal(kind("black_swan_xlg.jpg"), "I");
    assert.equal(kind("a_Ai_.jpg"), "I");
    assert.equal(kind("a_Vi_.jpg"), "I");
    assert.equal(kind("S01E01.1080p.mkv"), "V");
    for (const f of ["Old.Clip.rmvb", "Phone.3gp", "Track.opus"]) assert.equal(kind(f), "V", f);
    assert.ok(!has("/x/"), "a host outside the gateway network must not be followed");
  } finally { server.close(); fs.rmSync(tmp, { recursive: true, force: true }); }
});
