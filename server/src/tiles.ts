import type { Db } from './db.js';
import { isGeohash, TILE_LEN } from './geohash.js';

export const MAX_TILES = 64;

/** [suffix, passes, okWeight, rttMs] */
export type CellEvidence = [string, number, number, number | null];

export interface TileResponse {
  tile: string;
  fcc: string | null;
  cells: CellEvidence[];
}

/** Parses the `ids` query parameter. Returns unique ids in request order, or null if invalid. */
export function parseTileIds(raw: string | undefined): string[] | null {
  if (!raw) return null;
  const ids = raw.split(',');
  if (ids.length < 1 || ids.length > MAX_TILES) return null;
  if (!ids.every((id) => isGeohash(id, TILE_LEN))) return null;
  return [...new Set(ids)];
}

// Per pass: w = 0.5 ^ (age_days(last_t) / 180), frac = (ok + 0.5 slow) / total.
// Grouped by cell: passes = sum(w), okWeight = sum(w * frac), rtt = mean over ok/slow.
// The range predicate on the C-collated cell column uses trip_cells_carrier_cell_idx.
const CROWD_SQL = `
SELECT req.tile,
       substr(tc.cell, 6, 2) AS suffix,
       sum(p.w)::float8 AS passes,
       sum(p.w * (tc.n_ok + 0.5::float8 * tc.n_slow) / nullif(tc.n_ok + tc.n_slow + tc.n_fail, 0))::float8 AS ok_weight,
       (sum(tc.rtt_sum)::float8 / nullif(sum(tc.n_rtt), 0))::float8 AS rtt_ms
FROM unnest($2::text[]) AS req(tile)
JOIN trip_cells tc
  ON tc.carrier = $1
 AND tc.cell >= req.tile COLLATE "C"
 AND tc.cell < (req.tile || '~') COLLATE "C"
CROSS JOIN LATERAL (
  SELECT power(0.5::float8, greatest(0::float8, extract(epoch FROM now() - tc.last_t)::float8 / 86400) / 180) AS w
) p
GROUP BY req.tile, substr(tc.cell, 6, 2)
ORDER BY req.tile, suffix`;

const FCC_SQL = `SELECT tile, bits FROM fcc_tiles WHERE carrier = $1 AND tile = ANY($2::text[])`;

const round3 = (x: number) => Math.round(x * 1000) / 1000;

export async function getTiles(db: Db, carrier: string, ids: string[]): Promise<TileResponse[]> {
  const [crowd, fcc] = await Promise.all([
    db.query<{ tile: string; suffix: string; passes: number; ok_weight: number | null; rtt_ms: number | null }>(
      CROWD_SQL,
      [carrier, ids],
    ),
    db.query<{ tile: string; bits: Uint8Array }>(FCC_SQL, [carrier, ids]),
  ]);

  const tiles = new Map<string, TileResponse>(ids.map((tile) => [tile, { tile, fcc: null, cells: [] }]));
  for (const row of fcc.rows) {
    const t = tiles.get(row.tile);
    if (t) t.fcc = Buffer.from(row.bits).toString('base64');
  }
  for (const row of crowd.rows) {
    tiles.get(row.tile)?.cells.push([
      row.suffix,
      round3(Number(row.passes)),
      round3(Number(row.ok_weight ?? 0)),
      row.rtt_ms == null ? null : Math.round(Number(row.rtt_ms)),
    ]);
  }
  return [...tiles.values()];
}
