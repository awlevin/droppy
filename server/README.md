# Droppy server

Collects connectivity samples from the Droppy iOS app and serves per-carrier coverage
tiles that merge crowd evidence with FCC coverage claims. The API contract and the
coverage model are in [`../docs/API.md`](../docs/API.md).

Node 22 (22.13+ for the FCC importer, which reads GeoPackages with `node:sqlite`),
TypeScript, Hono, Postgres. Deploys to Vercel; tests run against PGlite
(Postgres in WASM), so they need no database.

## Environment

| Variable         | Used by             | Notes                                                                 |
|------------------|---------------------|-----------------------------------------------------------------------|
| `DATABASE_URL`   | server, scripts     | `postgres://...`. Add `?sslmode=require` for hosted databases (Neon). |
| `CRON_SECRET`    | `/v1/admin/prune`   | Long random string. Vercel cron sends it as `Authorization: Bearer`.  |
| `FCC_USERNAME`   | `ingest:fcc`        | The email of your FCC National Broadband Map account.                 |
| `FCC_HASH_VALUE` | `ingest:fcc`        | Your FCC public data API token.                                        |
| `PORT`           | `npm run dev`       | Default 8787.                                                         |

## Run locally

```sh
npm install
docker run -d -p 5432:5432 -e POSTGRES_PASSWORD=postgres postgres:17   # or any Postgres
export DATABASE_URL=postgres://postgres:postgres@localhost:5432/postgres
npm run migrate        # idempotent; run it after every schema change
npm run dev            # http://localhost:8787 (map at /, API under /v1)
npm test               # PGlite, no database needed
npm run typecheck
```

## Import FCC coverage (Colorado)

Get an API token at broadbandmap.fcc.gov (sign in, then "Manage API Access"), then:

```sh
export FCC_USERNAME=you@example.com FCC_HASH_VALUE=...
export DATABASE_URL=...   # the database to fill (production is fine)
npm run ingest:fcc -- --state 08 --bbox 37,-109.05,41,-102.04
```

This lists the latest mobile hexagon-coverage files for the state, downloads the
4G/5G GeoPackages for Verizon, AT&T, T-Mobile and UScellular, converts the H3 hexagons
to geohash-7 cells and upserts 256-byte bitmaps into `fcc_tiles`. Calls are spaced
about 6.5 s apart (the API allows roughly 10 a minute) and converting takes a couple of
minutes per carrier, so expect a long run. Re-running merges by per-cell max, so
importing neighboring states later fills in border tiles.

Options: `--carriers verizon,att,tmobile`, `--as-of YYYY-MM-DD` (default: latest
release), `--files a.zip,b.gpkg` (import already-downloaded files, no API calls; the
carrier comes from the `brandname` column), `--dry-run`, `--keep-downloads`.

`--bbox south,west,north,east` marks every tile fully inside the box as imported even
where no carrier claims coverage; without it only tiles touched by some carrier's
coverage count as imported, and the rest stay `fcc: null` (prior 1/1).

## Deploy to Vercel with Neon

1. Create a Neon database (directly, or through the Vercel Marketplace, which sets
   `DATABASE_URL` for you). Use the pooled connection string, with `sslmode=require`.
2. Create a Vercel project with **Root Directory** `server`. Framework preset "Other",
   no build command needed.
3. Set `DATABASE_URL` and `CRON_SECRET` in the project's environment variables.
4. From your machine: `DATABASE_URL=<neon url> npm run migrate`.
5. Deploy (`vercel deploy --prod`, or push to the connected Git repo).

`vercel.json` rewrites every path to `api/[[...route]].ts` (the Hono app; Vercel
serves `public/index.html` at `/` directly) and schedules a daily cron on
`GET /v1/admin/prune`, which deletes raw samples older than 90 days. Pass aggregates
(`trip_cells`) are kept; they hold no device ids. Tile responses are CDN-cacheable for
about 15 minutes.
