import { randomUUID } from 'node:crypto';
import { PGlite } from '@electric-sql/pglite';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { createApp } from '../src/app.js';
import { decodeBounds, encode } from '../src/geohash.js';
import { migrate } from '../src/migrate.js';

const DAY = 24 * 3600 * 1000;
const TILE = encode(39.7392, -104.9903, 5); // Denver
const EMPTY_TILE = '9q8yy';

let db: PGlite;
let app: ReturnType<typeof createApp>;

beforeAll(async () => {
  db = new PGlite();
  await migrate(db);
  await migrate(db); // idempotent
  app = createApp(db, { cronSecret: 'test-secret' });
});

afterAll(async () => {
  await db.close();
});

function centerOf(cell: string) {
  const b = decodeBounds(cell);
  return { lat: (b.south + b.north) / 2, lon: (b.west + b.east) / 2 };
}

function sample(cell: string, tripId: string, outcome: string, rttMs: number | null, ageMs: number, extra: object = {}) {
  return {
    id: randomUUID(),
    tripId,
    carrier: 'verizon',
    t: new Date(Date.now() - ageMs).toISOString(),
    ...centerOf(cell),
    acc: 8,
    speed: 25,
    course: 90,
    outcome,
    rttMs,
    radio: 'LTE',
    trigger: 'scheduled',
    ...extra,
  };
}

const post = (body: unknown) =>
  app.request('/v1/samples', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });

const tiles = async (query: string) => {
  const res = await app.request(`/v1/tiles?${query}`);
  return { res, body: (await res.json()) as any };
};

describe('upload and tiles', () => {
  it('aggregates passes without double counting and serves recency-weighted evidence', async () => {
    const tripA = randomUUID();
    const tripB = randomUUID();
    const k3 = `${TILE}k3`;
    const k4 = `${TILE}k4`;
    const old = 18 * DAY; // w = 0.5 ^ (18 / 180)
    const a1 = sample(k3, tripA, 'ok', 100, old + 3000);
    const a2 = sample(k3, tripA, 'ok', 200, old + 2000);
    const batch = [
      a1,
      a2,
      sample(k3, tripA, 'slow', 2000, old + 1000),
      sample(k3, tripA, 'fail', null, old),
      sample(k3, tripB, 'slow', 1600, 60_000),
      sample(k4, tripB, 'nopath', null, 60_000),
      sample(k3, tripB, 'ok', 50, 60_000, { carrier: 'att' }),
      { ...a1, outcome: 'fail' }, // same id inside the batch
      { ...a2, id: a2.id.toUpperCase() }, // same id, different case
    ];
    const deviceId = randomUUID();

    const first = await post({ deviceId, app: 'droppy-ios/1.0 (1)', samples: batch });
    expect(first.status).toBe(200);
    expect(await first.json()).toEqual({ accepted: 7, duplicates: 2, rejected: 0 });

    const again = await post({ deviceId, samples: batch });
    expect(await again.json()).toEqual({ accepted: 0, duplicates: 9, rejected: 0 });

    const { res, body } = await tiles(`carrier=verizon&ids=${EMPTY_TILE},${TILE}`);
    expect(res.status).toBe(200);
    expect(res.headers.get('cache-control')).toBe('public, max-age=600, s-maxage=900, stale-while-revalidate=3600');
    expect(body.carrier).toBe('verizon');
    expect(body.generatedAt).toMatch(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
    // Trip A in k3: 2 ok, 1 slow, 1 fail -> frac 0.625, w 0.933. Trip B in k3: 1 slow -> 0.5, w ~1.
    // rtt = (100 + 200 + 2000 + 1600) / 4. The att sample stays out of verizon's tiles.
    expect(body.tiles).toEqual([
      { tile: EMPTY_TILE, fcc: null, cells: [] },
      {
        tile: TILE,
        fcc: null,
        cells: [
          ['k3', 1.933, 1.083, 975],
          ['k4', 1, 0, null],
        ],
      },
    ]);

    const att = await tiles(`carrier=att&ids=${TILE}`);
    expect(att.body.tiles[0].cells).toEqual([['k3', 1, 1, 50]]);
  });

  it('prunes old raw samples but keeps aggregates', async () => {
    expect((await app.request('/v1/admin/prune')).status).toBe(401);
    const wrong = await app.request('/v1/admin/prune', { headers: { authorization: 'Bearer nope' } });
    expect(wrong.status).toBe(401);

    await db.query(`UPDATE samples SET t = now() - interval '91 days' WHERE outcome = 'nopath'`);
    const res = await app.request('/v1/admin/prune', { headers: { authorization: 'Bearer test-secret' } });
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ deletedSamples: 1, done: true });
    const kept = await db.query<{ n: number }>(`SELECT count(*)::int AS n FROM trip_cells`);
    expect(kept.rows[0]!.n).toBe(4);
  });
});

describe('validation', () => {
  it('skips invalid samples individually and counts them', async () => {
    const trip = randomUUID();
    const cell = `${TILE}zz`;
    const swiftStyle = sample(cell, trip, 'fail', null, 0, { speed: -1, course: -1 });
    delete (swiftStyle as Record<string, unknown>).rttMs; // Codable omits nil optionals
    delete (swiftStyle as Record<string, unknown>).radio;
    const batch = [
      sample(cell, trip, 'ok', 90, 1000),
      swiftStyle,
      sample(cell, trip, 'ok', 90, 0, { id: 'not-a-uuid' }),
      sample(cell, trip, 'ok', 90, 0, { lat: 91 }),
      sample(cell, trip, 'ok', 90, 0, { acc: 150 }),
      sample(cell, trip, 'ok', 90, 31 * DAY),
      sample(cell, trip, 'ok', 90, -11 * 60_000),
      sample(cell, trip, 'ok', 90, 0, { carrier: 'sprint' }),
      sample(cell, trip, 'meh', 90, 0),
      sample(cell, trip, 'ok', 90, 0, { trigger: 'whim' }),
      sample(cell, trip, 'ok', 90, 0, { t: '2026-12-20 10:00:00' }),
      'garbage',
    ];
    const res = await post({ deviceId: randomUUID(), samples: batch });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ accepted: 2, duplicates: 0, rejected: 10 });
  });

  it('rejects malformed envelopes', async () => {
    const ok = sample(`${TILE}zz`, randomUUID(), 'ok', 90, 0);
    expect((await post('{nope')).status).toBe(400);
    expect((await post({ samples: [ok] })).status).toBe(400);
    expect((await post({ deviceId: 'abc', samples: [ok] })).status).toBe(400);
    expect((await post({ deviceId: randomUUID(), samples: {} })).status).toBe(400);
    expect((await post({ deviceId: randomUUID(), samples: Array(1001).fill(ok) })).status).toBe(400);
  });

  it('rejects bad tile requests', async () => {
    const bad = [
      `carrier=sprint&ids=${TILE}`,
      `ids=${TILE}`,
      'carrier=verizon',
      'carrier=verizon&ids=',
      'carrier=verizon&ids=9WF2X',
      'carrier=verizon&ids=9wf2',
      'carrier=verizon&ids=9wf2a', // "a" is not in the geohash alphabet
      `carrier=verizon&ids=${TILE},`,
      `carrier=verizon&ids=${Array(65).fill(TILE).join(',')}`,
    ];
    for (const q of bad) expect((await app.request(`/v1/tiles?${q}`)).status, q).toBe(400);
    expect((await app.request(`/v1/tiles?carrier=other&ids=${Array(64).fill(TILE).join(',')}`)).status).toBe(200);
  });

  it('answers ping and health', async () => {
    expect((await app.request('/v1/ping')).status).toBe(204);
    expect((await app.request('/v1/ping', { method: 'HEAD' })).status).toBe(204);
    const health = await app.request('/v1/health');
    expect(await health.json()).toEqual({ ok: true, db: true });
  });
});
