# TMDB request policy

RMM Flix uses TMDB (The Movie Database) for posters, ratings, backdrops and
details. The standard RMM Flix package embeds no shared TMDB credentials; a user
may optionally configure authorized credentials in Settings. Any custom build
that embeds credentials must treat obfuscation as recoverable, not as secrecy.
All requests go through one process, `rmm-flix/tmdb_worker.mjs`.

## When TMDB is asked

Only for:

1. titles shown on the **homepage**;
2. results of a **search the user typed** (sent once the query has been unchanged
   for about a second, never while typing);
3. **details** of a title the user opens or that is shown on the homepage (ratings,
   runtime, cast, backdrop), when they are not cached yet.

Never during:

- indexing and the background index refresh (`indexer_tsv.mjs` has no TMDB code);
- building the homepage (`home_builder.mjs` has no TMDB code);
- folder browsing: cards are answered from the cache only; titles never seen
  before are marked *pending* and looked up only if they later appear on the
  homepage or in a search;
- playback: background refreshes wait while a video plays;
- any processing of the whole index.

Every `/resolve` request from the player carries its context (`home`, `search` or
`cache`); anything else counts as `cache`.

## Limits

| Limit | Value |
|---|---|
| Spacing between requests | 120 ms |
| Items of one call that may be looked up | 60 (the rest come from the cache) |
| New title searches | 400 per hour (manual refreshes included) |
| Ctrl+R (manual refresh) | once per title per 10 minutes, at most 120 titles per hour, never while TMDB is paused |
| Background refreshes and re-checks | 150 per player session, deferred while a video plays |
| "No match" re-check | after 7 days |
| Failed lookup | retried after 1 hour; a failure is never stored as "no match" |
| Genres | fetched once with the first search, not at start-up; a failure is retried after 10 minutes |

Identical requests are de-duplicated: many cards of the same title cause one search
and one poster download.

## Rate limiting and outages

- **HTTP 429**: all requests pause until `Retry-After` (otherwise 2^n seconds,
  at most 300 s). A short pause (10 s or less) is waited out within a search, up to
  3 attempts.
- **Circuit breaker**: 5 failures in a row (network error, 5xx or 429) pause
  every TMDB request for 60 s, then 2, 4 … up to 30 minutes on repeated failures.
  HTTP 401 pauses for 30 minutes at once. After a pause one probe request is sent.
- **While paused**: nothing is sent, including Ctrl+R, details and poster
  downloads. Cached posters, ratings and details stay visible; details show their
  cached part. A manual refresh does not bypass the pause.

## Session lifetime

One worker serves one player session. It exits when its player closes, when a newer
player starts, or when its player process is gone (killed or crashed). A sleeping
PC does not end it. Session limits therefore reset with each player start.

## Statistics

`GET http://127.0.0.1:47821/tmdb-stats` (local only) reports request counts by
kind and status, image downloads, 429s, breaker state, search budget, background
usage, playback state and the credential *source* (never the values).

## Testing

Tests run against a local fake TMDB server, never against the real service. The
worker honours its test hooks (fake API and image URLs, smaller limits; listed in
the header of `tmdb_worker.mjs`) only with `DFX_TEST_GUARD=1`; the launcher clears
them. The test suites count every request on both the fake server and the worker.
