// FCC coverage bitmaps: 1024 cells x 2 bits = 256 bytes per tile.
// Cell i lives at bits ((i & 3) * 2) of byte (i >> 2). Levels are 0..3.

export const BITMAP_BYTES = 256;
export const CELLS = 1024;

/** Packs one level byte per cell (1024 bytes) into a 256-byte bitmap. */
export function pack(levels: Uint8Array): Uint8Array {
  const out = new Uint8Array(BITMAP_BYTES);
  for (let i = 0; i < CELLS; i++) {
    out[i >> 2]! |= ((levels[i] ?? 0) & 3) << ((i & 3) * 2);
  }
  return out;
}

export function unpack(bits: Uint8Array): Uint8Array {
  const out = new Uint8Array(CELLS);
  for (let i = 0; i < CELLS; i++) out[i] = level(bits, i);
  return out;
}

export function level(bits: Uint8Array, i: number): number {
  return ((bits[i >> 2] ?? 0) >> ((i & 3) * 2)) & 3;
}

/** Per-cell maximum of two bitmaps. (Bitwise OR would turn 1 | 2 into 3.) */
export function mergeMax(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out = new Uint8Array(BITMAP_BYTES);
  for (let byte = 0; byte < BITMAP_BYTES; byte++) {
    const x = a[byte] ?? 0;
    const y = b[byte] ?? 0;
    let v = 0;
    for (let shift = 0; shift < 8; shift += 2) {
      v |= Math.max((x >> shift) & 3, (y >> shift) & 3) << shift;
    }
    out[byte] = v;
  }
  return out;
}
