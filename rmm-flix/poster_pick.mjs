// Chooses the card picture from the images found in a media folder. Pure functions (unit-tested in tests/).
// Gateway folders hold one video and one picture whose file name carries no information (black_swan_xlg.jpg,
// a_Ai_.jpg), and series folders can hold two pictures (a portrait poster and a wide backdrop). The name therefore only
// breaks ties; the SHAPE decides: a poster is portrait, about 2:3.
export const POSTER_ASPECT = 2 / 3;

// Lower is better. null/unknown dimensions rank after known-good shapes but before wide banners.
export function shapePenalty(dims) {
  if (!dims || !(dims.w > 0) || !(dims.h > 0)) return 1.5;
  const a = dims.w / dims.h;
  if (a > 1.45) return 3 + a;                 // wide: backdrop / banner / screenshot
  return Math.abs(Math.log(a / POSTER_ASPECT)); // 0 at exactly 2:3, grows as the shape moves away
}

// cands: [{ ...anything, rank: number (name score, higher is better), dims: {w,h}|null, order: number }]
// Too-small images (< 64 px on a side) are never chosen. Returns the best candidate or null.
export function pickPoster(cands) {
  const ok = (cands || []).filter((c) => !c.dims || (c.dims.w >= 64 && c.dims.h >= 64));
  if (!ok.length) return null;
  return [...ok].sort((x, y) =>
    shapePenalty(x.dims) - shapePenalty(y.dims) || (y.rank || 0) - (x.rank || 0) || (x.order || 0) - (y.order || 0))[0];
}
