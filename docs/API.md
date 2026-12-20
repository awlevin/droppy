# Droppy server API and coverage model

This is the contract between the iOS app and the server. Both sides implement the
coverage model below, and they must agree, so change this file first.

Base URL: `https://<deployment>/v1`. All bodies are JSON. Times are ISO 8601 UTC.

## Concepts

- **Cell**: a 7-character geohash (about 150 m x 120 m in Colorado). Coverage is
  estimated per cell, per carrier.
- **Tile**: a 5-character geohash (about 4.9 km x 3.9 km). A tile holds 32 x 32 =
  1024 cells. The app downloads coverage one tile at a time.
- **Cell suffix**: the last two characters of a cell inside its tile. The cell index
  inside a tile is `(b32(suffix[0]) << 5) | b32(suffix[1])`, where `b32` is the
  position in the geohash alphabet `0123456789bcdefghjkmnpqrstuvwxyz`.
- **Carrier**: one of `verizon`, `att`, `tmobile`, `uscellular`, `other`. MVNOs
  report their host network (Visible is `verizon`, Mint is `tmobile`, and so on).
- **Sample**: one connectivity check made by a phone at a place and time.
- **Pass**: one trip through one cell. Samples are grouped into passes so that a
  phone that sampled a cell ten times on one drive counts once, not ten times.

## Sample outcomes

| outcome  | meaning                                                         | counts as |
|----------|-----------------------------------------------------------------|-----------|
| `ok`     | cellular TCP connect succeeded in <= 1500 ms                    | 1.0 ok    |
| `slow`   | cellular TCP connect succeeded, but took > 1500 ms              | 0.5 ok    |
| `fail`   | cellular path claimed to be up, but the connect timed out (4 s) | 0 ok      |
| `nopath` | the phone had no cellular data path at all                      | 0 ok      |

`trigger` says why the sample was taken: `scheduled` (regular cadence), `edge`
(dense sampling near a known or suspected dead-zone edge), or `path` (the phone's
cellular path changed state just now; these mark edges precisely).

## Endpoints

### `GET /v1/ping` and `HEAD /v1/ping`

Returns `204 No Content`. A cheap reachability target.

### `GET /v1/health`

`200 {"ok": true, "db": true}`. If the database is unreachable, `503` with `"db": false`.

### `POST /v1/samples`

Request:

```json
{
  "deviceId": "6f1c2a3e-...-uuid",
  "app": "droppy-ios/1.0 (42)",
  "samples": [
    {
      "id": "c0a8...-uuid",
      "tripId": "9b2d...-uuid",
      "carrier": "verizon",
      "t": "2026-12-20T21:04:05.123Z",
      "lat": 39.7392,
      "lon": -104.9903,
      "acc": 6.5,
      "speed": 29.4,
      "course": 241.0,
      "outcome": "ok",
      "rttMs": 84,
      "radio": "LTE",
      "trigger": "scheduled"
    }
  ]
}
```

- `id`: a UUID the phone generates. Uploads are idempotent: re-sending a sample
  with a known `id` is a no-op. Clients retry freely.
- `acc`: horizontal accuracy in meters. Samples with `acc > 100` are rejected.
- `speed` (m/s) and `course` (degrees) may be `null`.
- `rttMs` is present for `ok` and `slow`, and `null` otherwise.
- `radio` is a short radio technology label (`NR`, `NRNSA`, `LTE`, `3G`, `2G`) or `null`.
- At most 1000 samples per request. `t` must be within the last 30 days and no
  more than 10 minutes in the future. Invalid samples are skipped individually.
  The request fails only if the envelope itself is malformed.

Response `200`:

```json
{"accepted": 118, "duplicates": 2, "rejected": 0}
```

### `GET /v1/tiles?carrier=verizon&ids=9wf2x,9wf2z`

Up to 64 tile ids per call. Response `200`:

```json
{
  "carrier": "verizon",
  "generatedAt": "2026-12-20T21:05:00Z",
  "tiles": [
    {
      "tile": "9wf2x",
      "fcc": "<base64 of 256 bytes, or null>",
      "cells": [["k3", 4.731, 3.902, 180], ["k4", 1.0, 0.0, null]]
    }
  ]
}
```

Each tile in `ids` appears exactly once, in request order, even if it is empty
(`"fcc": null, "cells": []`).

`cells` holds crowd evidence for each cell that has any:
`[suffix, passes, okWeight, rttMs]`. `passes` and `okWeight` are
recency-weighted (see below). `rttMs` is the mean connect time over `ok`/`slow`
samples, or `null`.

`fcc` is a 2-bit-per-cell bitmap of the FCC's claimed coverage for this carrier:
1024 cells x 2 bits = 256 bytes. For cell index `i`, the value is
`(bytes[i >> 2] >> ((i & 3) * 2)) & 3`:

| value | FCC claim                                          |
|-------|----------------------------------------------------|
| 0     | no claimed 4G/5G coverage                          |
| 1     | outdoor stationary coverage only (environment 0)   |
| 2     | in-vehicle 4G LTE coverage (environment 1)         |
| 3     | in-vehicle 5G-NR coverage (environment 1)          |

`fcc: null` means the FCC data has not been imported for this tile, which is
different from "imported and shows no coverage".

Responses are cacheable: `Cache-Control: public, max-age=600, s-maxage=900, stale-while-revalidate=3600`.

## Server-side aggregation

For each `(tripId, cell)`, the server keeps counters `n_ok`, `n_slow`, `n_fail`
(`fail` and `nopath` both count as fail), `rtt_sum` and `n_rtt` over `ok` and `slow`,
and `last_t`. A pass contributes:

```
frac   = (n_ok + 0.5 * n_slow) / (n_ok + n_slow + n_fail)
w      = 0.5 ^ (age_days(last_t) / 180)      # recency half-life: 180 days
passes += w
okWeight += w * frac
```

## Coverage model (shared by the app and any map UI)

Each cell gets a Beta prior from the FCC claim, and evidence is added to it:

| FCC claim                     | alpha0 | beta0 |
|-------------------------------|--------|-------|
| not imported (`fcc: null`)    | 1.0    | 1.0   |
| 0: no claimed coverage        | 0.4    | 1.6   |
| 1: outdoor only               | 1.2    | 0.8   |
| 2: in-vehicle LTE             | 1.8    | 0.2   |
| 3: in-vehicle 5G              | 1.9    | 0.1   |

The app merges crowd evidence with the phone's own local evidence. Own passes
are weighted `x1.5` on top of the crowd's, which already includes this phone's
uploads, so the phone's own history counts about 2.5 times as much as a stranger's.

```
passes = crowd.passes + 1.5 * own.passes
ok     = crowd.ok     + 1.5 * own.ok
p      = (alpha0 + ok) / (alpha0 + beta0 + passes)
```

Classification:

- `unknown`: FCC not imported and `passes < 0.5`
- `dead`: `p < 0.35`
- `spotty`: `p < 0.70`, or mean RTT > 1500 ms
- `good`: everything else
