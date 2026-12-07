# Deploying StrixCharts

StrixCharts is **one Python process** (FastAPI + uvicorn) that serves a pre-built web app (`web/`) and a JSON/binary/WebSocket API.
There is no database and no separate frontend server. State is plain files in `data/`.

Pick a path:

| You want | Path | Effort |
|---|---|---|
| Use it on your own PC (Windows) | **A** | double-click |
| Use it on your own PC (Linux / macOS) | **B** | one command |
| Reach it from anywhere, with HTTPS and a password | **C** (Docker + Caddy) | ~20 min |
| A VPS but no Docker | **D** (systemd + reverse proxy) | ~30 min |

---

## 0. Read this first (applies to every path)

**1. Check that Binance answers from where the server will run.** Live mode, the DOM and the POC-"after range" check all call Binance directly.

```bash
curl -s -o /dev/null -w "archive: %{http_code}\n" https://data.binance.vision/data/futures/um/daily/aggTrades/BTCUSDT/BTCUSDT-aggTrades-2025-10-10.zip.CHECKSUM
curl -s -o /dev/null -w "futures: %{http_code}\n" https://fapi.binance.com/fapi/v1/ping
```

`200` on both = fine. `451` = Binance refuses that location (the app shows the same message). Many cloud datacentre IP ranges, especially in the US, are refused. If `futures` fails but `archive` works, history and replay still work; only Live/DOM/Heatmap do not. Pick a VPS region where both return 200 before you build anything.

**2. The app has no login.** Anyone who can reach the port can: trigger archive downloads (disk fill: up to 31 days per request), spend your Binance request weight, overwrite your saved drawings, and append to `data/client_errors.log` without limit. Therefore:
- Locally: it binds to `127.0.0.1` only, which is safe. Leave it that way.
- On a server: **never publish port 8765**. Put HTTPS and a password in front of it (paths C and D do).

**3. Hard requirements of the code**
- **Exactly one worker process.** Jobs, the live hub and the order book are in-memory singletons. Never run `--workers 2` or several replicas.
- **Serve it at the root of a domain** (`https://charts.example.com/`), not under a sub-path (`/strix/`). The frontend calls absolute paths such as `/api/candles`.
- **Persist `data/`.** `data/days` is a re-downloadable cache, `data/live` is saved live trades, **`data/drawings` is the only irreplaceable part**.
- **The reverse proxy must pass WebSockets** (`/api/live/ws`) and must not buffer responses.
- Keep the server clock correct (NTP). Live mode measures delay against Binance's clock.

**4. Sizing (my estimate, not measured with real archives).** 1 vCPU / 2 GB RAM is a sensible floor, because a day is converted in memory when first loaded. Disk: the README states 4-12 MB per BTC day, so 50 GB is generous.

---

## A. Windows, local (the original way)

1. Unzip into a normal folder (not inside the zip), e.g. `Documents\StrixCharts`.
2. Double-click `Start.bat`. First start downloads a private Python via `uv` into `.tools` / `.venv` (about 300 MB).
3. Browser opens at `http://localhost:8765`. Close the black window to stop.

If SmartScreen warns: **More info > Run anyway**.

## B. Linux / macOS, local

Needs Python 3.12 or newer (the original targets 3.13; the code ran on 3.12 in my tests).

```bash
unzip StrixCharts-replica.zip && cd StrixCharts-replica
./start.sh                  # creates .venv, installs pinned deps, starts, opens the browser
./start.sh --no-browser     # same, headless
ORDERFLOW_PORT=9000 ./start.sh   # different port
```

Open `http://localhost:8765`.

---

## C. VPS with Docker + Caddy (recommended for remote access)

Caddy gets a Let's Encrypt certificate automatically and adds the password. The app container is **not** published to the internet.

### C1. Prepare the server
- Any Linux VPS, in a region that passed check 0.1. Open inbound **80 and 443** only.
- Create a DNS **A record**: `charts.example.com` to the server's IP. Wait until `dig +short charts.example.com` shows it.
- Install Docker: <https://docs.docker.com/engine/install/> (includes the `docker compose` plugin).

### C2. Upload the project
```bash
scp StrixCharts-replica.zip you@SERVER:~ 
ssh you@SERVER
unzip StrixCharts-replica.zip && cd StrixCharts-replica
```

### C3. Configure
```bash
cp deploy/.env.example deploy/.env
docker run --rm caddy:2 caddy hash-password --plaintext 'CHOOSE-A-LONG-PASSWORD'
```
Edit `deploy/.env`: set `DOMAIN`, `AUTH_USER`, and paste the hash into `AUTH_HASH`.
**Double every `$` in the hash (`$$`)**, otherwise Docker Compose treats `$2a$14$...` as variables and login will fail.

### C4. Start
```bash
docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d --build
docker compose -f deploy/docker-compose.yml logs -f      # watch the certificate being issued
```
Open `https://charts.example.com`, enter your user/password, pick BTCUSDT + a day, press **Load**.

### C5. Operate
```bash
# status / logs
docker compose -f deploy/docker-compose.yml ps
docker compose -f deploy/docker-compose.yml logs --tail 100 strixcharts

# update after changing code
docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d --build

# back up drawings (the only irreplaceable data)
docker compose -f deploy/docker-compose.yml exec strixcharts tar czf - -C /app/data drawings > drawings-backup.tgz

# free disk: delete cached days (they re-download on demand)
docker compose -f deploy/docker-compose.yml exec strixcharts sh -c 'rm -rf /app/data/days/* /app/data/raw/*'

# stop (data volume is kept)  /  stop AND delete all data
docker compose -f deploy/docker-compose.yml down
docker compose -f deploy/docker-compose.yml down -v
```

---

## D. VPS without Docker (systemd + reverse proxy)

```bash
sudo useradd -r -m -d /opt/strixcharts strix
unzip StrixCharts-replica.zip                       # then copy its contents in:
sudo cp -r StrixCharts-replica/. /opt/strixcharts/
sudo chown -R strix: /opt/strixcharts
sudo -u strix bash -c 'cd /opt/strixcharts && python3 -m venv .venv && .venv/bin/pip install -r requirements.txt && mkdir -p data'
sudo cp /opt/strixcharts/deploy/strixcharts.service /etc/systemd/system/
sudo systemctl enable --now strixcharts
curl -s http://127.0.0.1:8765/api/health
```

The service listens on `127.0.0.1:8765` only. Put a reverse proxy in front.

**Caddy** (simplest), `/etc/caddy/Caddyfile`:
```
charts.example.com {
	basic_auth {
		strix <paste output of: caddy hash-password>
	}
	reverse_proxy 127.0.0.1:8765 {
		flush_interval -1
	}
}
```

**nginx** (note the WebSocket headers and `proxy_buffering off`; add `auth_basic` yourself, e.g. with `htpasswd`):
```nginx
server {
    server_name charts.example.com;
    listen 443 ssl;   # certificates via certbot
    auth_basic "StrixCharts";
    auth_basic_user_file /etc/nginx/.htpasswd;

    location / {
        proxy_pass http://127.0.0.1:8765;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_buffering off;
        proxy_read_timeout 3600s;     # live websocket stays open
        client_max_body_size 4m;
    }
}
```

---

## E. Rebuilding the frontend (only if you edit `frontend/src`)

End users never need Node. The built app is already in `web/`.

```bash
cd frontend
npm ci
npm run typecheck
npm run build        # writes ../web
npm run dev          # hot-reload on :5173, proxies /api to :8765 (run the server too)
```
Then rebuild the Docker image (`web/` is copied into it).

---

## F. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Page loads, every API call is 404 | App served under a sub-path. Use a (sub)domain root. |
| Live bar stays amber/red, "reconnecting" | Proxy is not passing WebSockets, or is buffering. Add the Upgrade headers / `flush_interval -1`. |
| "Binance does not allow access ... from your location" | HTTP 451. Move the server to a region/provider Binance accepts (check 0.1). History/replay still work. |
| "No Binance archive for ... on ..." | Day is today/yesterday-early, or before the symbol existed. Archives appear the next morning (~07:00-08:30 UTC). Use Live/Replay-of-today. |
| Login prompt rejects the right password (Docker) | `$` in the hash not doubled to `$$` in `deploy/.env`. |
| Certificate not issued | DNS not pointing at the server yet, or ports 80/443 blocked. |
| Port 8765 busy (local) | The launcher picks 8766, 8767... automatically; the console shows which. |
| Odd behaviour with 2 browsers/replicas | Do not scale out; single worker only. |
| Something failed in the page | Look in `data/client_errors.log`. |

---

## G. What was and was not tested for this package

Tested, in a Linux sandbox: clean `npm ci` + typecheck + build reproduces the shipped `web/` byte-for-byte; backend starts and every history endpoint answers; the project's own engine test suite passes (261,219 checks, 0 failures) on synthetic BTC/ETH/SOL days; `start.sh` from a clean copy; the Docker `CMD` (uvicorn on `0.0.0.0`, one worker) in an image-shaped directory; TLS validation through `truststore` on Linux; graceful 502 when Binance is unreachable.

**Not tested** (sandbox limits): the Docker image build itself and the Caddy container; real Binance downloads and the live WebSocket/DOM path (needs network access to Binance); behaviour on Windows beyond reading `Start.bat`.
