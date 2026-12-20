// Reads FCC BDC mobile hexagon-coverage GeoPackages (SQLite) and unzips downloads.
import { closeSync, createReadStream, openSync, writeSync } from 'node:fs';
import { basename, join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { Unzip, UnzipInflate } from 'fflate';

export interface CoverageRow {
  h3: string;
  technology: number;
  environment: number;
  brand: string | null;
}

// Attribute columns we need, matched case-insensitively ignoring "_" and spaces.
const COLUMN_NAMES = {
  h3: ['h3res9id', 'h3res9', 'h3id', 'h3index', 'h3', 'hexid', 'hex'],
  technology: ['technology', 'tech', 'technologycode', 'techcode'],
  environment: ['environmnt', 'environment', 'environmt', 'env'],
  brand: ['brandname', 'brand', 'providername'],
} as const;

type Field = keyof typeof COLUMN_NAMES;

const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9]/g, '');
const quote = (s: string) => `"${s.replace(/"/g, '""')}"`;

function findColumns(columns: string[]): Partial<Record<Field, string>> {
  const byNorm = new Map(columns.map((c) => [norm(c), c]));
  const found: Partial<Record<Field, string>> = {};
  for (const field of Object.keys(COLUMN_NAMES) as Field[]) {
    for (const candidate of COLUMN_NAMES[field]) {
      const col = byNorm.get(candidate);
      if (col) {
        found[field] = col;
        break;
      }
    }
  }
  found.h3 ??= columns.find((c) => norm(c).startsWith('h3'));
  return found;
}

function featureTables(db: DatabaseSync): string[] {
  try {
    const rows = db.prepare(`SELECT table_name FROM gpkg_contents WHERE data_type = 'features'`).all();
    const names = rows.map((r) => String(r.table_name));
    if (names.length > 0) return names;
  } catch {
    // Not a proper GeoPackage; fall back to scanning every table.
  }
  return db
    .prepare(`SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'gpkg%' AND name NOT LIKE 'rtree%' AND name NOT LIKE 'sqlite%'`)
    .all()
    .map((r) => String(r.name));
}

const toNumber = (v: unknown): number => (typeof v === 'bigint' ? Number(v) : Number(v ?? NaN));

function toH3(v: unknown): string {
  if (typeof v === 'bigint') return v.toString(16);
  if (typeof v === 'number') return BigInt(v).toString(16);
  const s = String(v ?? '').trim().toLowerCase();
  return s.length === 16 && s.startsWith('0') ? s.slice(1) : s;
}

/** Streams coverage rows from every feature table in the GeoPackage. */
export function* readCoverageRows(path: string, log: (msg: string) => void = () => {}): Generator<CoverageRow> {
  const db = new DatabaseSync(path, { readOnly: true });
  try {
    for (const table of featureTables(db)) {
      const columns = db
        .prepare(`PRAGMA table_info(${quote(table)})`)
        .all()
        .map((r) => String(r.name));
      const col = findColumns(columns);
      if (!col.h3 || !col.technology || !col.environment) {
        log(`  skipping table ${table}: missing h3/technology/environment columns (has: ${columns.join(', ')})`);
        continue;
      }
      const select = [col.h3, col.technology, col.environment, col.brand]
        .map((c) => (c ? quote(c) : 'NULL'))
        .join(', ');
      const stmt = db.prepare(`SELECT ${select} FROM ${quote(table)}`);
      stmt.setReadBigInts(true);
      stmt.setReturnArrays?.(true);
      for (const row of stmt.iterate() as Iterable<unknown>) {
        const [h3, technology, environment, brand] = Array.isArray(row) ? row : Object.values(row as object);
        yield {
          h3: toH3(h3),
          technology: toNumber(technology),
          environment: toNumber(environment),
          brand: brand == null ? null : String(brand),
        };
      }
    }
  } finally {
    db.close();
  }
}

/** Extracts every .gpkg in a zip into destDir, streaming (the files can be large). */
export async function extractGeoPackages(zipPath: string, destDir: string): Promise<string[]> {
  const written: string[] = [];
  const open = new Set<number>();
  let failure: Error | null = null;
  const unzip = new Unzip();
  unzip.register(UnzipInflate);
  unzip.onfile = (file) => {
    const wanted = /\.gpkg$/i.test(file.name) && !file.name.includes('__MACOSX');
    const dest = join(destDir, basename(file.name));
    const fd = wanted ? openSync(dest, 'w') : null;
    if (fd !== null) {
      open.add(fd);
      written.push(dest);
    }
    file.ondata = (err, chunk, final) => {
      if (err) {
        failure ??= err;
        return;
      }
      if (fd === null) return;
      for (let off = 0; off < chunk.length; ) off += writeSync(fd, chunk, off);
      if (final) {
        closeSync(fd);
        open.delete(fd);
      }
    };
    file.start();
  };
  try {
    for await (const chunk of createReadStream(zipPath)) {
      unzip.push(chunk as Uint8Array);
      if (failure) break;
    }
    if (!failure) unzip.push(new Uint8Array(0), true);
  } finally {
    for (const fd of open) closeSync(fd);
  }
  if (failure || open.size > 0) {
    const why = failure ? String(failure) : 'truncated archive';
    throw new Error(`could not unzip ${zipPath} (${why}); unzip it yourself and pass the .gpkg with --files`);
  }
  return written;
}
