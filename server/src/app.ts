import { createHash, timingSafeEqual } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { Hono } from 'hono';
import { bodyLimit } from 'hono/body-limit';
import { cors } from 'hono/cors';
import type { Db } from './db.js';
import { isCarrier } from './model.js';
import { envelopeSchema, ingestSamples } from './samples.js';
import { getTiles, parseTileIds } from './tiles.js';

export interface AppOptions {
  /** Secret for /v1/admin/*. Defaults to process.env.CRON_SECRET, read per request. */
  cronSecret?: string;
}

const PRUNE_AFTER_DAYS = 90;
const PRUNE_BATCH = 10_000;
const PRUNE_BUDGET_MS = 40_000;

const TILE_CACHE = 'public, max-age=600, s-maxage=900, stale-while-revalidate=3600';

/** ISO 8601 without milliseconds; Foundation's default ISO parser rejects fractions. */
const isoSeconds = (d: Date) => d.toISOString().replace(/\.\d{3}Z$/, 'Z');

function sameSecret(given: string, expected: string): boolean {
  const a = createHash('sha256').update(given).digest();
  const b = createHash('sha256').update(expected).digest();
  return timingSafeEqual(a, b);
}

let indexHtml: Promise<string> | undefined;

export function createApp(db: Db, options: AppOptions = {}) {
  const app = new Hono();

  app.use('*', cors({ origin: '*', allowMethods: ['GET', 'HEAD', 'OPTIONS'] }));

  app.onError((err, c) => {
    console.error(err);
    return c.json({ error: 'internal error' }, 500);
  });
  app.notFound((c) => c.json({ error: 'not found' }, 404));

  app.get('/', async (c) => {
    indexHtml ??= readFile(new URL('../public/index.html', import.meta.url), 'utf8');
    try {
      return c.html(await indexHtml);
    } catch {
      indexHtml = undefined;
      return c.notFound();
    }
  });

  // GET handlers also answer HEAD.
  app.get('/v1/ping', (c) => c.body(null, 204));

  app.get('/v1/health', async (c) => {
    c.header('Cache-Control', 'no-store');
    try {
      await db.query('SELECT 1');
      return c.json({ ok: true, db: true });
    } catch (err) {
      console.error('health check failed', err);
      return c.json({ ok: false, db: false }, 503);
    }
  });

  app.post(
    '/v1/samples',
    bodyLimit({ maxSize: 2 * 1024 * 1024, onError: (c) => c.json({ error: 'body too large' }, 413) }),
    async (c) => {
      let body: unknown;
      try {
        body = JSON.parse(await c.req.text());
      } catch {
        return c.json({ error: 'body is not valid JSON' }, 400);
      }
      const envelope = envelopeSchema.safeParse(body);
      if (!envelope.success) {
        return c.json({ error: 'malformed envelope', issues: envelope.error.issues.slice(0, 5) }, 400);
      }
      const result = await ingestSamples(db, envelope.data.deviceId, envelope.data.samples);
      return c.json(result);
    },
  );

  app.get('/v1/tiles', async (c) => {
    const carrier = c.req.query('carrier') ?? '';
    if (!isCarrier(carrier)) return c.json({ error: 'unknown carrier' }, 400);
    const ids = parseTileIds(c.req.query('ids'));
    if (!ids) return c.json({ error: 'ids must be 1 to 64 comma-separated 5-character geohashes' }, 400);
    const tiles = await getTiles(db, carrier, ids);
    c.header('Cache-Control', TILE_CACHE);
    return c.json({ carrier, generatedAt: isoSeconds(new Date()), tiles });
  });

  // Vercel cron calls this daily with "Authorization: Bearer $CRON_SECRET".
  app.get('/v1/admin/prune', async (c) => {
    const secret = options.cronSecret ?? process.env.CRON_SECRET;
    const auth = c.req.header('authorization') ?? '';
    if (!secret || !sameSecret(auth, `Bearer ${secret}`)) return c.json({ error: 'unauthorized' }, 401);

    const cutoff = new Date(Date.now() - PRUNE_AFTER_DAYS * 24 * 3600 * 1000);
    const started = Date.now();
    let deleted = 0;
    let done = false;
    while (Date.now() - started < PRUNE_BUDGET_MS) {
      const res = await db.query<{ n: number }>(
        `WITH del AS (
           DELETE FROM samples WHERE id IN (SELECT id FROM samples WHERE t < $1 LIMIT ${PRUNE_BATCH})
           RETURNING 1
         ) SELECT count(*)::int AS n FROM del`,
        [cutoff.toISOString()],
      );
      const n = Number(res.rows[0]?.n ?? 0);
      deleted += n;
      if (n < PRUNE_BATCH) {
        done = true;
        break;
      }
    }
    c.header('Cache-Control', 'no-store');
    return c.json({ deletedSamples: deleted, cutoff: isoSeconds(cutoff), done });
  });

  return app;
}
