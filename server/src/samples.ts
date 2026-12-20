import { z } from 'zod';
import type { Db } from './db.js';
import { encode } from './geohash.js';
import { CARRIERS, OUTCOMES, TRIGGERS } from './model.js';

export const MAX_SAMPLES = 1000;
const MAX_AGE_MS = 30 * 24 * 3600 * 1000;
const MAX_FUTURE_MS = 10 * 60 * 1000;

// Any hex UUID (Postgres accepts all of them; iOS sends uppercase v4).
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// ISO 8601 date-time with an explicit offset; fractional seconds optional.
const ISO_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/;

const uuid = z.string().regex(UUID_RE);

export const envelopeSchema = z.object({
  deviceId: uuid,
  app: z.string().max(200).nullish(),
  samples: z.array(z.unknown()).max(MAX_SAMPLES),
});

// Swift's Codable omits nil optionals, so "missing" and null mean the same thing.
const sampleSchema = z.object({
  id: uuid,
  tripId: uuid,
  carrier: z.enum(CARRIERS),
  t: z.string().regex(ISO_RE),
  lat: z.number().min(-90).max(90),
  lon: z.number().min(-180).max(180),
  acc: z.number().min(0).max(100),
  speed: z.number().nullish(),
  course: z.number().nullish(),
  outcome: z.enum(OUTCOMES),
  rttMs: z.number().min(0).max(3_600_000).nullish(),
  radio: z.string().nullish(),
  trigger: z.enum(TRIGGERS),
});

/** A validated sample, shaped like the samples table, ready for jsonb_to_recordset. */
export interface SampleRow {
  id: string;
  trip_id: string;
  carrier: string;
  t: string;
  lat: number;
  lon: number;
  acc: number;
  speed: number | null;
  course: number | null;
  outcome: string;
  rtt_ms: number | null;
  radio: string | null;
  trigger: string;
  cell: string;
}

/** Validates one sample. Returns null if it should be rejected. */
export function parseSample(input: unknown, nowMs: number): SampleRow | null {
  const r = sampleSchema.safeParse(input);
  if (!r.success) return null;
  const s = r.data;
  const tMs = Date.parse(s.t);
  if (!Number.isFinite(tMs) || tMs < nowMs - MAX_AGE_MS || tMs > nowMs + MAX_FUTURE_MS) return null;
  return {
    id: s.id.toLowerCase(),
    trip_id: s.tripId.toLowerCase(),
    carrier: s.carrier,
    t: new Date(tMs).toISOString(),
    lat: s.lat,
    lon: s.lon,
    acc: s.acc,
    // CoreLocation reports unknown speed/course as -1.
    speed: s.speed != null && s.speed >= 0 ? s.speed : null,
    course: s.course != null && s.course >= 0 ? s.course : null,
    outcome: s.outcome,
    rtt_ms: s.rttMs != null ? Math.round(s.rttMs) : null,
    radio: s.radio ? s.radio.slice(0, 32) : null,
    trigger: s.trigger,
    cell: encode(s.lat, s.lon, 7),
  };
}

export interface IngestResult {
  accepted: number;
  duplicates: number;
  rejected: number;
}

// Inserts the batch and folds only the newly inserted rows into trip_cells, in
// one statement, so retries and concurrent re-uploads never double count.
const INSERT_SQL = `
WITH input AS (
  SELECT * FROM jsonb_to_recordset($1::jsonb) AS x(
    id uuid, trip_id uuid, carrier text, t timestamptz, lat double precision,
    lon double precision, acc real, speed real, course real, outcome text,
    rtt_ms integer, radio text, "trigger" text, cell text
  )
),
ins AS (
  INSERT INTO samples (id, device_id, trip_id, carrier, t, lat, lon, acc, speed, course,
                       outcome, rtt_ms, radio, "trigger", cell)
  SELECT id, $2::uuid, trip_id, carrier, t, lat, lon, acc, speed, course,
         outcome, rtt_ms, radio, "trigger", cell
  FROM input
  ON CONFLICT (id) DO NOTHING
  RETURNING trip_id, cell, carrier, t, outcome, rtt_ms, acc
),
agg AS (
  SELECT trip_id, cell, carrier,
         count(*) FILTER (WHERE outcome = 'ok')::int AS n_ok,
         count(*) FILTER (WHERE outcome = 'slow')::int AS n_slow,
         count(*) FILTER (WHERE outcome IN ('fail', 'nopath'))::int AS n_fail,
         coalesce(sum(rtt_ms) FILTER (WHERE outcome IN ('ok', 'slow')), 0)::bigint AS rtt_sum,
         count(rtt_ms) FILTER (WHERE outcome IN ('ok', 'slow'))::int AS n_rtt,
         min(t) AS first_t,
         max(t) AS last_t
  FROM ins
  WHERE acc <= 65 -- coarser fixes are kept raw but do not count as a pass through a 150 m cell
  GROUP BY trip_id, cell, carrier
),
upsert AS (
  INSERT INTO trip_cells AS tc (trip_id, cell, carrier, n_ok, n_slow, n_fail, rtt_sum, n_rtt, first_t, last_t)
  SELECT trip_id, cell, carrier, n_ok, n_slow, n_fail, rtt_sum, n_rtt, first_t, last_t FROM agg
  ON CONFLICT (trip_id, cell, carrier) DO UPDATE SET
    n_ok    = tc.n_ok + EXCLUDED.n_ok,
    n_slow  = tc.n_slow + EXCLUDED.n_slow,
    n_fail  = tc.n_fail + EXCLUDED.n_fail,
    rtt_sum = tc.rtt_sum + EXCLUDED.rtt_sum,
    n_rtt   = tc.n_rtt + EXCLUDED.n_rtt,
    first_t = LEAST(tc.first_t, EXCLUDED.first_t),
    last_t  = GREATEST(tc.last_t, EXCLUDED.last_t)
  RETURNING 1
)
SELECT (SELECT count(*) FROM ins)::int AS inserted, (SELECT count(*) FROM upsert)::int AS passes`;

export async function ingestSamples(
  db: Db,
  deviceId: string,
  samples: unknown[],
  nowMs: number = Date.now(),
): Promise<IngestResult> {
  const rows: SampleRow[] = [];
  const seen = new Set<string>();
  let rejected = 0;
  let duplicates = 0;
  for (const input of samples) {
    const row = parseSample(input, nowMs);
    if (!row) rejected++;
    else if (seen.has(row.id)) duplicates++;
    else {
      seen.add(row.id);
      rows.push(row);
    }
  }
  if (rows.length === 0) return { accepted: 0, duplicates, rejected };

  const res = await db.query<{ inserted: number }>(INSERT_SQL, [JSON.stringify(rows), deviceId.toLowerCase()]);
  const inserted = Number(res.rows[0]?.inserted ?? 0);
  return { accepted: inserted, duplicates: duplicates + rows.length - inserted, rejected };
}
