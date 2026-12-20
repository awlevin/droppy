import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { PGlite } from '@electric-sql/pglite';
import { zipSync } from 'fflate';
import { cellToLatLng, latLngToCell } from 'h3-js';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { createApp } from '../src/app.js';
import { level, mergeMax, pack, unpack } from '../src/fcc/bitmap.js';
import { FccImporter } from '../src/fcc/ingest.js';
import { cellIndex, encode, tilesInsideBbox } from '../src/geohash.js';
import { migrate } from '../src/migrate.js';

describe('bitmap', () => {
  it('packs, unpacks and merges by per-cell max', () => {
    const a = new Uint8Array(1024).map((_, i) => (i * 7) % 4);
    const b = new Uint8Array(1024).map((_, i) => (i * 5 + 1) % 4);
    expect(unpack(pack(a))).toEqual(a);
    expect(level(pack(a), 3)).toBe(1); // 21 % 4

    const merged = unpack(mergeMax(pack(a), pack(b)));
    expect(merged).toEqual(a.map((v, i) => Math.max(v, b[i]!)));
    // OR would turn 1 | 2 into 3.
    const one = pack(new Uint8Array(1024).fill(1));
    const two = pack(new Uint8Array(1024).fill(2));
    expect(unpack(mergeMax(one, two))).toEqual(new Uint8Array(1024).fill(2));
  });
});

type Row = [brand: string, technology: number, environment: number, h3: string];

/** A minimal GeoPackage: gpkg_contents plus one feature table with BDC columns. */
function writeGeoPackage(path: string, rows: Row[], names = ['brandname', 'technology', 'environmnt', 'h3_res9_id']) {
  const db = new DatabaseSync(path);
  const [brand, tech, env, h3] = names;
  db.exec(`
    CREATE TABLE gpkg_contents (table_name TEXT PRIMARY KEY, data_type TEXT NOT NULL, identifier TEXT);
    INSERT INTO gpkg_contents VALUES ('coverage', 'features', 'coverage');
    CREATE TABLE coverage (fid INTEGER PRIMARY KEY, geom BLOB, providerid INTEGER, ${brand} TEXT, frn TEXT,
      ${tech} INTEGER, mindown INTEGER, minup INTEGER, minsignal INTEGER, ${env} INTEGER, ${h3} TEXT);
  `);
  const insert = db.prepare(
    `INSERT INTO coverage (providerid, ${brand}, frn, ${tech}, mindown, minup, minsignal, ${env}, ${h3})
     VALUES (1, ?, '0000000000', ?, 5, 1, -100, ?, ?)`,
  );
  for (const r of rows) insert.run(...r);
  db.close();
}

describe('FCC import', () => {
  let pg: PGlite;
  let dir: string;
  let app: ReturnType<typeof createApp>;

  beforeAll(async () => {
    pg = new PGlite();
    await migrate(pg);
    app = createApp(pg);
    dir = mkdtempSync(join(tmpdir(), 'droppy-fcc-test-'));
  });

  afterAll(async () => {
    await pg.close();
    rmSync(dir, { recursive: true, force: true });
  });

  // Level of the geohash-7 cell holding an H3 cell's center, as served by /v1/tiles.
  async function fccLevel(carrier: string, h3: string): Promise<number | null> {
    const [lat, lng] = cellToLatLng(h3);
    const cell = encode(lat, lng, 7);
    return tileLevel(carrier, cell.slice(0, 5), cellIndex(cell.slice(5)));
  }

  async function tileBits(carrier: string, tile: string): Promise<Uint8Array | null> {
    const body = (await (await app.request(`/v1/tiles?carrier=${carrier}&ids=${tile}`)).json()) as any;
    const fcc = body.tiles[0].fcc as string | null;
    return fcc === null ? null : new Uint8Array(Buffer.from(fcc, 'base64'));
  }

  async function tileLevel(carrier: string, tile: string, index: number): Promise<number | null> {
    const bits = await tileBits(carrier, tile);
    return bits === null ? null : level(bits, index);
  }

  const denver = latLngToCell(39.7392, -104.9903, 9);
  const mountains = latLngToCell(39.0, -106.0, 9);
  const plains3g = latLngToCell(40.5, -103.0, 9);
  const bbox = { south: 38.0, west: -105.1, north: 38.1, east: -105.0 };

  it('puts the right levels in the right cells and marks imported tiles', async () => {
    const gpkg = join(dir, 'first.gpkg');
    writeGeoPackage(gpkg, [
      ['Verizon', 400, 0, denver], // 1
      ['Verizon', 400, 1, denver], // 2, the max for denver
      ['Verizon', 500, 0, denver], // 1
      ['Verizon', 500, 1, mountains], // 3
      ['Verizon', 300, 1, plains3g], // 3G: ignored
      ['AT&amp;T', 500, 0, denver], // 1
      ['Viaero', 400, 1, denver], // unknown carrier: ignored
    ]);
    const importer = new FccImporter({ workDir: dir });
    await importer.addFile(gpkg);
    const summary = await importer.write(pg, { bbox, asOf: '2026-06-30' });
    expect(summary.carriers.sort()).toEqual(['att', 'verizon']);

    expect(await fccLevel('verizon', denver)).toBe(2);
    expect(await fccLevel('verizon', mountains)).toBe(3);
    expect(await fccLevel('att', denver)).toBe(1);
    expect(await fccLevel('att', mountains)).toBe(0); // imported via verizon's coverage, but none for att
    expect(await fccLevel('tmobile', denver)).toBeNull(); // not part of this run
    const [lat, lng] = cellToLatLng(plains3g);
    expect(await tileBits('verizon', encode(lat, lng, 5))).toBeNull(); // never touched

    // A tile fully inside the bbox is imported with no coverage.
    const bboxTile = tilesInsideBbox(bbox)[0]!;
    expect(await tileBits('att', bboxTile)).toEqual(new Uint8Array(256));

    // The whole hexagon is painted, not just its center: ~0.1 km2 over ~0.018 km2 cells.
    const rows = await pg.query<{ bits: Uint8Array }>(`SELECT bits FROM fcc_tiles WHERE carrier = 'verizon'`);
    const counts = [0, 0, 0, 0];
    for (const { bits } of rows.rows) for (const v of unpack(bits)) counts[v]!++;
    expect(counts[2]).toBeGreaterThanOrEqual(4); // denver
    expect(counts[2]).toBeLessThanOrEqual(12);
    expect(counts[3]).toBeGreaterThanOrEqual(4); // mountains
    expect(counts[1]).toBe(0);
  });

  it('merges a second import by per-cell max, reading zips with looser column names', async () => {
    const gpkg = join(dir, 'second.gpkg');
    writeGeoPackage(
      gpkg,
      [
        ['Verizon Wireless', 400, 0, denver], // 1: must not lower or OR into the existing 2
        ['AT&T Mobility', 500, 1, denver], // 3
      ],
      ['BrandName', 'Technology', 'Environmnt', 'H3_RES9_ID'],
    );
    const zip = join(dir, 'bdc_08_130077_mobile_broadband_h3_D25_15sep2026.zip');
    writeFileSync(zip, zipSync({ 'nested/second.gpkg': new Uint8Array(readFileSync(gpkg)) }));

    const importer = new FccImporter({ workDir: dir });
    await importer.addFile(zip);
    await importer.write(pg, { asOf: '2026-09-15' });

    expect(await fccLevel('verizon', denver)).toBe(2);
    expect(await fccLevel('att', denver)).toBe(3);
    expect(await fccLevel('verizon', mountains)).toBe(3); // untouched rows keep their data
  });
});
