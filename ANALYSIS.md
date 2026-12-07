# StrixCharts: technical analysis

Source analysed: `StrixCharts-main.zip` (v1.0, MIT, 74 files). About 2,770 lines of Python (server), 7,540 lines of TypeScript/CSS (frontend), 1,180 lines of tests.

## 1. What it is

A local order-flow charting app for **Binance USDT-M futures (BTCUSDT, ETHUSDT, SOLUSDT)**: footprint candles, big-trade bubbles, volume/delta/CVD panes, VWAP with bands, volume profiles, moving averages, drawing tools, bar-by-bar replay, live mode, a DOM ladder and a (beta) liquidity heatmap. Read-only market data: no keys, no orders, no account.

## 2. Architecture

```
Browser (Vite-built SPA, TypeScript, Lightweight Charts 5.3.0)
   |  JSON + packed binary + WebSocket     (absolute paths: /api/...)
Python server (FastAPI + uvicorn, ONE process)
   |-- archive.py  download + verify (SHA-256) + convert daily zips -> data/days
   |-- store.py    compact per-day Parquet store + read helpers + replay feed encoder
   |-- bars.py     candles / footprint / VWAP / profiles via Polars (LRU cache of 24 results)
   |-- live.py     Binance REST+WS hub, rate limiter, gap filling, per-hour saves
   |-- book.py     order-book maintenance (snapshot + diff stream)
   |-- help.py     tiny Markdown->HTML converter that renders README as /help
   |-- app.py      routes, jobs, static files
Binance:  data.binance.vision (archive)  |  fapi.binance.com (REST)  |  fstream.binance.com (WS)
```

Design choice worth noting: **no database, no Node at runtime**. The built frontend is committed (`web/`) and served by Python; everything persistent is files under `data/`.

## 3. Data pipeline (history)

1. `POST /api/prepare` starts a background thread per request; the browser polls `/api/jobs/{id}`.
2. `archive._download`: fetches `<zip>.CHECKSUM` first (404 = "no archive"), streams the zip, verifies SHA-256, tolerates header/no-header CSV and microsecond timestamps.
3. `store.build_day` converts ~millions of aggTrades into three Parquet files (zstd level 9) plus `meta.json`:
   - `seconds.parquet`: OHLC, taker buy/sell volume, trade and order counts, running-delta high/low per second.
   - `grid.parquet`: one row per (second, price): buy/sell volume. **Every footprint, candle, VWAP and profile is derived from this 1-second grid.**
   - `big.parquet`: unaggregated big orders. An "order" = all fills on one side within one millisecond.
4. Prices/quantities are stored as **integers** (`price * 10^decimals`), so totals are exact and files small.
5. **Self-verification before a day counts as complete**: totals of trades, seconds and grid must agree; order counts must add up; open/close must match; the files are re-read and re-checked; the folder is built as `.part` and renamed; `meta.json` is written last. The raw zip is deleted afterwards.

A subtle, well-handled detail is `ever_big`: a replay at 09:00 must show what *was* big at 09:00, so each order is kept if it was in the top 0.1% **at any moment from its arrival on**, using a two-heap running threshold.

## 4. The engine (the core idea)

`frontend/src/engine.ts` is a pure, network-free trade engine. It ingests *slices* (a second in replay, shorter in live) and maintains candles, footprint cells, big orders, volume, delta, CVD, VWAP sums and profiles. Rules that make it trustworthy:
- It only **adds** slices, so slice length does not change the result.
- It holds nothing after `now`, so nothing can look into the future.
- **Replay, live and history share it**, so one set of calculations serves all three modes.
- Slices synthesised from Binance 1-minute candles carry a flag, so incomplete stretches can be hatched on the chart.

The test suite (`frontend/tests/engine.test.mjs`) enforces: a replay to the end of a day equals the server's chart for every feature; tampering with the future changes nothing; random step sizes equal one-go playback.

## 5. Live mode

- One `LiveService` per symbol; stops 10 min after the last client leaves; keeps 15 min of trades in memory for reconnects.
- Aggregated-trade WebSocket; on disconnect it reconnects and fetches **missed trades by id** (none missing, none twice).
- Gap between newest archive and the stream is filled newest-first from REST, saved **per hour** in `data/live/`, and swapped for the archive once it appears (checked every 10 min).
- `Limiter` follows Binance's own `x-mbx-used-weight-1m` header: background filling stops at 90% of the limit, foreground requests at 95%, and HTTP 429 pauses everything for as long as Binance asks. 451/418 are surfaced as "blocked from your location".
- Binance only serves single trades for the last 2 days; older gaps show 1-minute candles (striped).

## 6. Order book (DOM / heatmap)

`book.py` implements Binance's documented procedure: buffer `@depth@100ms`, take a 1000-level REST snapshot, drop stale events, require `U <= L <= u` on the first event and `pu == previous u` thereafter. On any break it **rebuilds rather than showing a wrong book**. Browsers receive a full copy then numbered diffs and ask for a resync if a number is missing. The heatmap (`heatmap.ts`) keeps a fixed ~10 MB grid and merges columns when full.

## 7. API surface

| Group | Endpoints |
|---|---|
| Meta | `GET /api/health`, `/api/symbols`, `/help`, static `/`, `/assets/*` |
| History | `POST /api/prepare`, `GET /api/jobs/{id}`, `/api/candles`, `/api/footprint`, `/api/bigtrades`, `/api/vwap`, `/api/profiles`, `/api/after_range` |
| Replay feed | `/api/feed_info`, `/api/feed` (packed binary), `/api/vwap_seconds` |
| Live | `/api/live/plan`, `/live/feed`, `/live/minutes`, `/live/replay`, `/live/replay_cancel`, `/live/upto`, `/live/fill`, `WS /api/live/ws`, `/live/book_state` |
| User data | `GET/PUT /api/drawings`, `POST /api/client_error` |
| Test only | `POST /api/test/book_drop` (404 unless `ORDERFLOW_TEST=1`) |

Input validation is solid: symbol whitelist, `date` typed params, tick-multiple row sizes, 31-day cap, 64-range cap, 2 MB drawing cap, completed-days-only for archives. Drawings are written atomically (`.part` then rename).

## 8. Frontend modules

`main.ts` (2,032 lines, the orchestrator and DOM wiring), `engine.ts`, `footprint.ts` (custom Lightweight-Charts series with three zoom-adaptive render modes), `profiles.ts`, `drawings.ts`, `bubbles.ts`, `heatmap.ts`, `ladder.ts`, `live.ts`, `replay.ts`, `vwap.ts`, `ma.ts`, `panes.ts`, `marks.ts`, `book.ts`, `urlState.ts` (whole view serialised into the URL), `ui.ts` (text scaling), `api.ts`. Single runtime dependency: `lightweight-charts@5.3.0`; dev: `typescript@7.0.2`, `vite@8.3.8`. Python pins: fastapi 0.165.0, uvicorn 0.54.0, polars 2.1.0, httpx 0.28.1, truststore 0.10.4, websockets 15.0.1.

## 9. Findings: strengths

- Rigorous correctness culture: integer units, cross-checked totals, atomic writes, "rebuild instead of guess" for the order book, and a differential test (replay == server).
- Gentle on Binance: checksum-verified archives, header-driven rate limiting.
- Zero-install story for end users; everything contained in one folder.
- Well-bounded memory (LRU cache, fixed heatmap grid, 15-min trade buffer).

## 10. Findings: risks and limits

1. **No authentication.** Safe on `127.0.0.1`; unsafe if exposed. `POST /api/prepare` can queue large downloads, `PUT /api/drawings` is open, `client_errors.log` grows without bound. See `DEPLOY.md` for the proxy-auth setup.
2. **Single-process by design** (module-level dicts `_jobs`, `_after_cache`, `live.hub`). Cannot be scaled horizontally. `_jobs` is never pruned (small leak).
3. **`HOST` is hard-coded to `127.0.0.1`** in `config.py` (port is configurable via `ORDERFLOW_PORT`). Containers therefore run `uvicorn` directly; the source was left untouched.
4. **Absolute `/api/...` URLs**: cannot be hosted under a sub-path without a code change.
5. **Windows-first packaging** (`Start.bat`, `uv`, Windows cert store comment), but the code itself is portable; verified on Linux with `truststore`.
6. **Geo-dependence**: Binance returns 451 for blocked regions and many datacentre ranges.
7. **Depends on two undocumented-stability sources**: the public archive's layout (`data.binance.vision`) and the `/market/ws` + `/public/ws` stream URLs. A Binance change would break history or live respectively.
8. Large single files (`main.ts` 2k lines, `profiles.ts`, `drawings.ts`) make changes riskier, though the engine is isolated and tested.

## 11. Replica verification (this package)

| Check | Result |
|---|---|
| `npm ci`, `tsc --noEmit`, `vite build` on a clean copy | succeeds; emits `index-Dm6hhRFw.js` and `index-sMFSjG0b.css`, the same hashed names as the shipped build |
| Byte comparison with shipped `web/` | JS, CSS, SVGs and PNG identical (md5); `index.html` identical apart from CRLF vs LF line endings |
| Diff of all source files vs original | identical; only additions are `start.sh`, `deploy/`, `DEPLOY.md`, `ANALYSIS.md` |
| `pip install -r requirements.txt` | all six pinned versions resolve and install |
| Real `store.build_day` on synthetic trades (BTC/ETH/SOL) | passes its internal consistency checks |
| All history endpoints | respond correctly; bad symbol returns a clean 400 |
| Project engine tests | **261,219 checks, 0 failures** |
| Live endpoint with Binance unreachable | clean `502`, server stays up |
| Not verifiable here | real Binance archive/live data, the Docker image build, Windows launcher |
