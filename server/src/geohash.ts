// Geohash helpers. A cell is a 7-character geohash, a tile is its 5-character
// prefix, and the last two characters (10 bits) are the cell's index in the tile.

export const BASE32 = '0123456789bcdefghjkmnpqrstuvwxyz';

const DECODE = new Map<string, number>([...BASE32].map((ch, i) => [ch, i]));

export const TILE_LEN = 5;
export const CELL_LEN = 7;
export const CELLS_PER_TILE = 1024;

/** Position of `ch` in the geohash alphabet, or -1. */
export function b32(ch: string): number {
  return DECODE.get(ch) ?? -1;
}

const VALID = /^[0123456789bcdefghjkmnpqrstuvwxyz]+$/;

export function isGeohash(s: string, length: number): boolean {
  return s.length === length && VALID.test(s);
}

/**
 * The first `nbits` bits of the geohash of (lat, lon) as an integer
 * (nbits <= 50 keeps it exact). Bits alternate lon, lat, lon, ... from the top.
 */
export function geohashBits(lat: number, lon: number, nbits: number): number {
  let latLo = -90;
  let latHi = 90;
  let lonLo = -180;
  let lonHi = 180;
  let bits = 0;
  for (let i = 0; i < nbits; i++) {
    let bit = 0;
    if (i % 2 === 0) {
      const mid = (lonLo + lonHi) / 2;
      if (lon >= mid) {
        bit = 1;
        lonLo = mid;
      } else {
        lonHi = mid;
      }
    } else {
      const mid = (latLo + latHi) / 2;
      if (lat >= mid) {
        bit = 1;
        latLo = mid;
      } else {
        latHi = mid;
      }
    }
    bits = bits * 2 + bit;
  }
  return bits;
}

/** Renders the top `precision * 5` bits from geohashBits as a geohash string. */
export function bitsToGeohash(bits: number, precision: number): string {
  let out = '';
  let rest = bits;
  for (let i = 0; i < precision; i++) {
    out = BASE32[rest % 32] + out;
    rest = Math.floor(rest / 32);
  }
  return out;
}

export function encode(lat: number, lon: number, precision: number = CELL_LEN): string {
  return bitsToGeohash(geohashBits(lat, lon, precision * 5), precision);
}

export interface Bounds {
  south: number;
  west: number;
  north: number;
  east: number;
}

export function decodeBounds(hash: string): Bounds {
  let latLo = -90;
  let latHi = 90;
  let lonLo = -180;
  let lonHi = 180;
  let even = true;
  for (const ch of hash) {
    const v = b32(ch);
    if (v < 0) throw new Error(`invalid geohash: ${hash}`);
    for (let mask = 16; mask >= 1; mask >>= 1) {
      const bit = (v & mask) !== 0;
      if (even) {
        const mid = (lonLo + lonHi) / 2;
        if (bit) lonLo = mid;
        else lonHi = mid;
      } else {
        const mid = (latLo + latHi) / 2;
        if (bit) latLo = mid;
        else latHi = mid;
      }
      even = !even;
    }
  }
  return { south: latLo, west: lonLo, north: latHi, east: lonHi };
}

/** Index of a cell inside its tile from the cell's 2-character suffix. */
export function cellIndex(suffix: string): number {
  return (b32(suffix[0] ?? '') << 5) | b32(suffix[1] ?? '');
}

export function suffixForIndex(index: number): string {
  return (BASE32[(index >> 5) & 31] ?? '') + (BASE32[index & 31] ?? '');
}

/** All tiles (5-char geohashes) lying entirely inside the bounding box. */
export function tilesInsideBbox(b: Bounds): string[] {
  const dLat = 180 / 2 ** 12; // 25 bits: 12 lat bits
  const dLon = 360 / 2 ** 13; // 13 lon bits
  const out: string[] = [];
  const i0 = Math.ceil((b.south + 90) / dLat);
  const i1 = Math.floor((b.north + 90) / dLat);
  const j0 = Math.ceil((b.west + 180) / dLon);
  const j1 = Math.floor((b.east + 180) / dLon);
  for (let i = i0; i < i1; i++) {
    for (let j = j0; j < j1; j++) {
      out.push(encode(-90 + (i + 0.5) * dLat, -180 + (j + 0.5) * dLon, TILE_LEN));
    }
  }
  return out;
}
