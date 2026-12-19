import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { normalizeGatewayUrl, parseGateways, safeDecode, decodeEntities } from "../rmm-flix/dfx_paths.mjs";

const cases = JSON.parse(fs.readFileSync(new URL("./gateway_cases.json", import.meta.url), "utf8"));

test("normalizeGatewayUrl matches the shared case table", () => {
  for (const [raw, want] of cases) assert.equal(normalizeGatewayUrl(raw), want, JSON.stringify(raw));
});

test("parseGateways: dedupes, normalizes, names, always includes the active gateway", () => {
  const list = parseGateways(
    [{ name: "ISP A", url: "http://192.0.2.10/index.html" }, "http://192.0.2.10/", { url: "http://10.0.0.5/" }, { url: "ftp://x/" }, null, 7],
    "http://192.168.0.9/");
  assert.deepEqual(list, [
    { name: "ISP A", url: "http://192.0.2.10/" },
    { name: "10.0.0.5", url: "http://10.0.0.5/" },
    { name: "192.168.0.9", url: "http://192.168.0.9/" },
  ]);
  assert.deepEqual(parseGateways(undefined, ""), []);
});

test("safeDecode never throws", () => {
  assert.equal(safeDecode("100%.mkv"), "100%.mkv");
  assert.equal(safeDecode("Tom%20%26%20Jerry"), "Tom & Jerry");
});

test("decodeEntities", () => {
  assert.equal(decodeEntities("Tom &amp; Jerry &#40;1992&#41; &lt;HD&gt; &#x41; &bogus;"), "Tom & Jerry (1992) <HD> A &bogus;");
});

import { pickPoster, shapePenalty } from "../rmm-flix/poster_pick.mjs";

test("pickPoster: portrait poster beats a wide backdrop regardless of name or order", () => {
  // series folder of the real server: two images with meaningless names (61 KB portrait, 243 KB wide)
  const best = pickPoster([
    { id: "a_Vi_", rank: 15, dims: { w: 1280, h: 720 }, order: 0 },
    { id: "a_Ai_", rank: 15, dims: { w: 500, h: 750 }, order: 1 },
  ]);
  assert.equal(best.id, "a_Ai_");
});

test("pickPoster: single image is used even when wide; tiny images never are", () => {
  assert.equal(pickPoster([{ id: "x", rank: 15, dims: { w: 1280, h: 720 }, order: 0 }]).id, "x");
  assert.equal(pickPoster([{ id: "t", rank: 99, dims: { w: 40, h: 40 }, order: 0 }]), null);
  assert.equal(pickPoster([]), null);
});

test("pickPoster: closest to 2:3 wins; name rank breaks exact shape ties", () => {
  const a = { id: "sq", rank: 50, dims: { w: 600, h: 600 }, order: 0 };
  const b = { id: "p", rank: 15, dims: { w: 680, h: 1000 }, order: 1 };
  assert.equal(pickPoster([a, b]).id, "p");
  const c = { id: "c1", rank: 15, dims: { w: 500, h: 750 }, order: 0 };
  const d = { id: "c2", rank: 65, dims: { w: 500, h: 750 }, order: 1 };
  assert.equal(pickPoster([c, d]).id, "c2");
  assert.ok(shapePenalty(null) < shapePenalty({ w: 1920, h: 1080 }));
});
