// Pure FCC coverage logic: carrier names, coverage levels, and H3 -> geohash cells.
import { cellToChildren, cellToLatLng, getResolution, isValidCell } from 'h3-js';
import { bitsToGeohash, geohashBits, TILE_LEN } from '../geohash.js';
import type { FccCarrier } from '../model.js';
import { pack } from './bitmap.js';

/** Maps an FCC provider or brand name to a carrier, or null for everyone else. */
export function carrierFromName(name: string | null | undefined): FccCarrier | null {
  const n = (name ?? '').toLowerCase();
  if (!n) return null;
  if (/verizon|cellco/.test(n)) return 'verizon';
  if (/\bat&(amp;)?t\b|\batt mobility\b|cingular/.test(n)) return 'att';
  if (/t-mobile|\btmobile\b|\bsprint\b/.test(n)) return 'tmobile';
  if (/\bu\.?\s?s\.?\s?cellular\b|united states cellular/.test(n)) return 'uscellular';
  return null;
}

/**
 * Coverage level for one FCC row: environment 0 (outdoor stationary) -> 1,
 * environment 1 (in-vehicle) with 4G LTE -> 2, with 5G-NR -> 3. 3G and anything
 * unrecognized -> 0 (ignored).
 */
export function levelFor(technology: number, environment: number): number {
  if (technology !== 400 && technology !== 500) return 0;
  if (environment === 0) return 1;
  if (environment === 1) return technology === 500 ? 3 : 2;
  return 0;
}

// An H3 cell of resolution <= 9 has its low 18 bits set (unused digits), so the
// rest (<= 42 bits) packs exactly into a double. Two spare bits hold the level.
const H3_HEX = /^[0-9a-f]{15}$/;

function packH3(h3: string): number | null {
  if (!H3_HEX.test(h3)) return null;
  const high = parseInt(h3.slice(0, 7), 16); // top 28 of 60 bits
  const low = parseInt(h3.slice(7), 16); // low 32 bits
  if ((low & 0x3ffff) !== 0x3ffff) return null;
  return high * 16384 + Math.floor(low / 262144);
}

function unpackH3(key: number): string {
  const high = Math.floor(key / 16384);
  const low = (key - high * 16384) * 262144 + 0x3ffff;
  return high.toString(16).padStart(7, '0') + low.toString(16).padStart(8, '0');
}

/**
 * Collects (H3 cell, level) pairs and keeps the max level per cell. The same
 * cell shows up in many rows (environments, technologies, speed tiers), so this
 * dedupes before the expensive geometry step. Memory stays near 8-16 bytes per
 * unique cell: entries live in a Float64Array that is sorted and compacted
 * whenever it fills up.
 */
export class H3Collector {
  private buf = new Float64Array(1 << 16);
  private n = 0;
  private odd = new Map<string, number>(); // cells that don't pack (resolution > 9)

  add(h3: string, level: number): void {
    const key = packH3(h3);
    if (key === null) {
      this.odd.set(h3, Math.max(level, this.odd.get(h3) ?? 0));
      return;
    }
    if (this.n === this.buf.length) {
      this.compact();
      if (this.n > this.buf.length / 2) {
        const bigger = new Float64Array(this.buf.length * 2);
        bigger.set(this.buf.subarray(0, this.n));
        this.buf = bigger;
      }
    }
    this.buf[this.n++] = key * 4 + level;
  }

  /** Sorts and keeps one entry per cell (the last of a run has the highest level). */
  private compact(): void {
    const a = this.buf.subarray(0, this.n).sort();
    let w = 0;
    for (let i = 0; i < a.length; i++) {
      const v = a[i]!;
      const next = a[i + 1];
      if (next !== undefined && Math.floor(next / 4) === Math.floor(v / 4)) continue;
      a[w++] = v;
    }
    this.n = w;
  }

  get size(): number {
    this.compact();
    return this.n + this.odd.size;
  }

  *cells(): Generator<[h3: string, level: number]> {
    this.compact();
    for (let i = 0; i < this.n; i++) {
      const v = this.buf[i]!;
      const key = Math.floor(v / 4);
      yield [unpackH3(key), v - key * 4];
    }
    yield* this.odd;
  }
}

/** Per tile, one level byte per cell while building. Keyed by the tile's 25 geohash bits. */
export type LevelGrid = Map<number, Uint8Array>;

/**
 * Paints one H3 cell into the grid: each of its resolution-11 children (49 for
 * a res-9 cell) marks the geohash-7 cell holding the child's center.
 * Returns false if the cell id is not a valid H3 cell.
 */
export function paintH3(grid: LevelGrid, h3: string, level: number): boolean {
  if (!isValidCell(h3)) return false;
  const points = getResolution(h3) < 11 ? cellToChildren(h3, 11) : [h3];
  for (const p of points) {
    const [lat, lng] = cellToLatLng(p);
    const bits = geohashBits(lat, lng, 35);
    const tileKey = Math.floor(bits / 1024);
    const idx = bits - tileKey * 1024;
    let cells = grid.get(tileKey);
    if (!cells) {
      cells = new Uint8Array(1024);
      grid.set(tileKey, cells);
    }
    if (cells[idx]! < level) cells[idx] = level;
  }
  return true;
}

/** Turns a level grid into 256-byte bitmaps keyed by tile string. */
export function packGrid(grid: LevelGrid): Map<string, Uint8Array> {
  const out = new Map<string, Uint8Array>();
  for (const [tileKey, cells] of grid) out.set(bitsToGeohash(tileKey, TILE_LEN), pack(cells));
  return out;
}
