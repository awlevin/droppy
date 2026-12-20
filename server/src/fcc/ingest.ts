// FCC coverage import: GeoPackages in, merged 2-bit tile bitmaps in fcc_tiles out.
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, join } from 'node:path';
import type { Db } from '../db.js';
import { type Bounds, tilesInsideBbox } from '../geohash.js';
import type { FccCarrier } from '../model.js';
import { BITMAP_BYTES } from './bitmap.js';
import { carrierFromName, H3Collector, type LevelGrid, levelFor, packGrid, paintH3 } from './coverage.js';
import { extractGeoPackages, readCoverageRows } from './geopackage.js';

export interface ImporterOptions {
  /** Only import these carriers. */
  carriers?: readonly FccCarrier[];
  /** Scratch space for unzipped files. Defaults to a new temp dir. */
  workDir?: string;
  log?: (msg: string) => void;
}

export interface WriteOptions {
  /**
   * Carriers this run covers. Every imported tile gets a row for each of them
   * (all zeros where a carrier has no coverage). Defaults to the carriers seen.
   */
  runCarriers?: readonly FccCarrier[];
  /** Tiles entirely inside this box count as imported even with no coverage. */
  bbox?: Bounds;
  asOf?: string | null;
}

export interface WriteSummary {
  carriers: FccCarrier[];
  tiles: number;
  rows: number;
}

export class FccImporter {
  private readonly collectors = new Map<FccCarrier, H3Collector>();
  private readonly carriers: Set<FccCarrier> | null;
  private readonly log: (msg: string) => void;
  private workDir: string | undefined;
  private ownsWorkDir = false;

  constructor(options: ImporterOptions = {}) {
    this.carriers = options.carriers ? new Set(options.carriers) : null;
    this.log = options.log ?? (() => {});
    this.workDir = options.workDir;
  }

  private scratchDir(): string {
    if (!this.workDir) {
      this.workDir = mkdtempSync(join(tmpdir(), 'droppy-fcc-'));
      this.ownsWorkDir = true;
    }
    return this.workDir;
  }

  /**
   * Reads a downloaded .zip or a .gpkg. Rows are attributed by their brandname
   * column, falling back to `carrier` (the provider the file was listed under).
   */
  async addFile(path: string, carrier: FccCarrier | null = null): Promise<void> {
    if (!/\.zip$/i.test(path)) {
      this.addGeoPackage(path, carrier);
      return;
    }
    const dir = join(this.scratchDir(), `unzip-${basename(path)}`);
    mkdirSync(dir, { recursive: true });
    try {
      const gpkgs = await extractGeoPackages(path, dir);
      if (gpkgs.length === 0) this.log(`  ${basename(path)}: no .gpkg inside, skipped`);
      for (const gpkg of gpkgs) this.addGeoPackage(gpkg, carrier);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  }

  addGeoPackage(path: string, carrier: FccCarrier | null = null): void {
    let rows = 0;
    let used = 0;
    const skipped = { tech: 0, carrier: 0, filtered: 0 };
    const unknownBrands = new Map<string, number>();
    for (const row of readCoverageRows(path, this.log)) {
      rows++;
      const level = levelFor(row.technology, row.environment);
      if (level === 0) {
        skipped.tech++;
        continue;
      }
      const c = carrierFromName(row.brand) ?? carrier;
      if (!c) {
        skipped.carrier++;
        const brand = row.brand ?? '(none)';
        unknownBrands.set(brand, (unknownBrands.get(brand) ?? 0) + 1);
        continue;
      }
      if (this.carriers && !this.carriers.has(c)) {
        skipped.filtered++;
        continue;
      }
      let collector = this.collectors.get(c);
      if (!collector) {
        collector = new H3Collector();
        this.collectors.set(c, collector);
      }
      collector.add(row.h3, level);
      used++;
    }
    this.log(
      `  ${basename(path)}: ${rows} rows, ${used} used, skipped ${skipped.tech} (3G/other tech or environment), ` +
        `${skipped.carrier} (unknown carrier), ${skipped.filtered} (carrier filter)`,
    );
    if (unknownBrands.size > 0) {
      this.log(`  unknown brands: ${[...unknownBrands].map(([b, n]) => `${b} (${n})`).join(', ')}`);
    }
  }

  seenCarriers(): FccCarrier[] {
    return [...this.collectors.keys()];
  }

  /** Converts collected H3 cells into bitmaps, one carrier at a time to bound memory. */
  buildTiles(): Map<FccCarrier, Map<string, Uint8Array>> {
    const out = new Map<FccCarrier, Map<string, Uint8Array>>();
    for (const [carrier, collector] of this.collectors) {
      const started = Date.now();
      const grid: LevelGrid = new Map();
      let cells = 0;
      let invalid = 0;
      for (const [h3, level] of collector.cells()) {
        if (!paintH3(grid, h3, level)) {
          invalid++;
          continue;
        }
        if (++cells % 500_000 === 0) this.log(`  ${carrier}: ${cells} H3 cells converted...`);
      }
      out.set(carrier, packGrid(grid));
      this.log(
        `${carrier}: ${cells} unique H3 cells -> ${grid.size} tiles in ${((Date.now() - started) / 1000).toFixed(1)}s` +
          (invalid ? ` (${invalid} invalid H3 ids skipped)` : ''),
      );
    }
    this.collectors.clear();
    return out;
  }

  /** Builds tiles and upserts them into fcc_tiles. */
  async write(db: Db, options: WriteOptions = {}): Promise<WriteSummary> {
    const built = this.buildTiles();
    const runCarriers = [...(options.runCarriers ?? built.keys())];
    const imported = importedTiles(built, options.bbox);
    let rows = 0;
    for (const carrier of runCarriers) {
      const tiles = built.get(carrier) ?? new Map<string, Uint8Array>();
      rows += await upsertFccTiles(db, carrier, imported, tiles, options.asOf ?? null);
      this.log(`${carrier}: wrote ${imported.length} tiles (${tiles.size} with coverage)`);
    }
    if (this.ownsWorkDir && this.workDir) rmSync(this.workDir, { recursive: true, force: true });
    return { carriers: runCarriers, tiles: imported.length, rows };
  }
}

/** Tiles touched by any carrier's coverage, plus tiles entirely inside the bbox. */
export function importedTiles(built: Map<FccCarrier, Map<string, Uint8Array>>, bbox?: Bounds): string[] {
  const tiles = new Set<string>();
  for (const byTile of built.values()) for (const tile of byTile.keys()) tiles.add(tile);
  if (bbox) for (const tile of tilesInsideBbox(bbox)) tiles.add(tile);
  return [...tiles].sort();
}

// Inserts bitmaps, merging with any existing row by per-cell MAX. For each byte,
// max(a & mask, b & mask) over the four 2-bit masks is the per-cell max, so the
// merge runs atomically inside the upsert.
const UPSERT_SQL = `
INSERT INTO fcc_tiles AS f (tile, carrier, bits, as_of, updated_at)
SELECT u.tile, $1, decode(u.hex, 'hex'), $4::date, now()
FROM unnest($2::text[], $3::text[]) AS u(tile, hex)
ON CONFLICT (tile, carrier) DO UPDATE SET
  bits = (
    SELECT decode(string_agg(lpad(to_hex(
             greatest(get_byte(f.bits, i) & 3,   get_byte(EXCLUDED.bits, i) & 3)
           | greatest(get_byte(f.bits, i) & 12,  get_byte(EXCLUDED.bits, i) & 12)
           | greatest(get_byte(f.bits, i) & 48,  get_byte(EXCLUDED.bits, i) & 48)
           | greatest(get_byte(f.bits, i) & 192, get_byte(EXCLUDED.bits, i) & 192)
           ), 2, '0'), '' ORDER BY i), 'hex')
    FROM generate_series(0, ${BITMAP_BYTES - 1}) AS i
  ),
  as_of = GREATEST(f.as_of, EXCLUDED.as_of),
  updated_at = now()`;

const ZEROS_HEX = '00'.repeat(BITMAP_BYTES);
const CHUNK = 500;

export async function upsertFccTiles(
  db: Db,
  carrier: FccCarrier,
  tiles: readonly string[],
  bitmaps: Map<string, Uint8Array>,
  asOf: string | null,
): Promise<number> {
  for (let i = 0; i < tiles.length; i += CHUNK) {
    const chunk = tiles.slice(i, i + CHUNK);
    const hex = chunk.map((t) => {
      const bits = bitmaps.get(t);
      return bits ? Buffer.from(bits).toString('hex') : ZEROS_HEX;
    });
    await db.query(UPSERT_SQL, [carrier, chunk, hex, asOf]);
  }
  return tiles.length;
}

const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

/** "..._h3_D25_15sep2026" -> "2026-09-15". */
export function asOfFromFileName(name: string): string | null {
  const m = /(\d{1,2})([a-z]{3})(\d{4})(?!.*\d{1,2}[a-z]{3}\d{4})/i.exec(name);
  if (!m) return null;
  const month = MONTHS.indexOf(m[2]!.toLowerCase());
  if (month < 0) return null;
  return `${m[3]}-${String(month + 1).padStart(2, '0')}-${m[1]!.padStart(2, '0')}`;
}
