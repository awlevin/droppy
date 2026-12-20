// Imports FCC BDC mobile coverage into fcc_tiles.
//
//   npm run ingest:fcc -- --state 08 --bbox 37,-109.05,41,-102.04
//   npm run ingest:fcc -- --files a.zip,b.gpkg [--carriers verizon,att]
//
// Options:
//   --state FIPS        state to download from the FCC API (e.g. 08 = Colorado)
//   --carriers a,b      only these carriers (verizon, att, tmobile, uscellular)
//   --bbox s,w,n,e      tiles entirely inside the box count as imported
//   --as-of YYYY-MM-DD  FCC data release (default: latest)
//   --files a.zip,...   import already-downloaded zips/GeoPackages instead of calling the API
//   --keep-downloads    keep downloaded zips (prints the directory)
//   --dry-run           build the tiles but don't write to the database
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { parseArgs } from 'node:util';
import { connectClient } from '../src/db.js';
import { FccApi, selectFiles, STATE_NAMES } from '../src/fcc/api.js';
import { asOfFromFileName, FccImporter, importedTiles } from '../src/fcc/ingest.js';
import type { Bounds } from '../src/geohash.js';
import { FCC_CARRIERS, type FccCarrier } from '../src/model.js';

const started = Date.now();
const log = (msg: string) => console.log(`[${((Date.now() - started) / 1000).toFixed(0).padStart(4)}s] ${msg}`);
const fail = (msg: string): never => {
  console.error(`error: ${msg}`);
  process.exit(1);
};

const { values: args } = parseArgs({
  options: {
    state: { type: 'string' },
    carriers: { type: 'string' },
    bbox: { type: 'string' },
    'as-of': { type: 'string' },
    files: { type: 'string' },
    'keep-downloads': { type: 'boolean', default: false },
    'dry-run': { type: 'boolean', default: false },
  },
});

const carriers = args.carriers?.split(',').map((c) => c.trim().toLowerCase()) as FccCarrier[] | undefined;
for (const c of carriers ?? []) {
  if (!(FCC_CARRIERS as readonly string[]).includes(c)) fail(`unknown carrier "${c}" (use ${FCC_CARRIERS.join(', ')})`);
}

let bbox: Bounds | undefined;
if (args.bbox) {
  const [south, west, north, east] = args.bbox.split(',').map(Number);
  if (![south, west, north, east].every((v) => v !== undefined && Number.isFinite(v)) || south! >= north! || west! >= east!) {
    fail('--bbox must be south,west,north,east');
  }
  bbox = { south: south!, west: west!, north: north!, east: east! };
}

let asOf = args['as-of'] ?? null;
if (asOf && !/^\d{4}-\d{2}-\d{2}$/.test(asOf)) fail('--as-of must be YYYY-MM-DD');

const files = args.files?.split(',').map((f) => f.trim()).filter(Boolean);
const state = args.state?.padStart(2, '0');
if (!files && !state) fail('pass --state FIPS (e.g. --state 08) or --files');
if (state && !STATE_NAMES[state]) fail(`unknown state FIPS code "${state}"`);

const workDir = mkdtempSync(join(tmpdir(), 'droppy-fcc-'));
const importer = new FccImporter({ carriers, workDir, log });

try {
  if (files) {
    for (const file of files) {
      log(`reading ${file}`);
      await importer.addFile(file);
      asOf ??= asOfFromFileName(file);
    }
  } else {
    const username = process.env.FCC_USERNAME;
    const hashValue = process.env.FCC_HASH_VALUE;
    if (!username || !hashValue) fail('set FCC_USERNAME and FCC_HASH_VALUE (your FCC API token)');
    const api = new FccApi({ username: username!, hashValue: hashValue!, log });
    asOf ??= await api.latestAvailabilityDate();
    log(`FCC data as of ${asOf}; listing mobile hexagon coverage files`);
    const records = await api.listMobileHexFiles(asOf);
    const { selected, skipped } = selectFiles(records, state!, carriers);
    const reasons = new Map<string, number>();
    for (const s of skipped) reasons.set(s.reason, (reasons.get(s.reason) ?? 0) + 1);
    log(`${records.length} files listed, ${selected.length} selected for ${STATE_NAMES[state!]}`);
    for (const [reason, n] of reasons) log(`  skipped ${n}: ${reason}`);
    if (selected.length === 0) fail('no files to import');
    for (const [i, { record, carrier }] of selected.entries()) {
      log(`(${i + 1}/${selected.length}) downloading ${record.file_name ?? record.file_id} [${carrier ?? 'carrier from rows'}]`);
      const dest = join(workDir, `${record.file_id}.zip`);
      await api.downloadGeoPackage(record.file_id, dest);
      await importer.addFile(dest, carrier);
      if (!args['keep-downloads']) rmSync(dest, { force: true });
    }
  }

  // With the API we looked at every carrier's files for the state, so carriers
  // with none get explicit "no coverage" tiles. Local files only vouch for
  // the carriers they contain.
  const runCarriers = carriers ?? (files ? importer.seenCarriers() : [...FCC_CARRIERS]);
  if (runCarriers.length === 0) fail('no coverage rows for any known carrier');
  log(`building tiles for ${runCarriers.join(', ')}`);

  if (args['dry-run']) {
    const built = importer.buildTiles();
    log(`dry run: ${importedTiles(built, bbox).length} tiles would be written per carrier`);
  } else {
    const db = await connectClient();
    try {
      const summary = await importer.write(db, { runCarriers, bbox, asOf });
      log(`done: ${summary.tiles} tiles x ${summary.carriers.length} carriers = ${summary.rows} rows upserted`);
    } finally {
      await db.end();
    }
  }
} finally {
  if (args['keep-downloads']) log(`downloads kept in ${workDir}`);
  else rmSync(workDir, { recursive: true, force: true });
}
