import pg from 'pg';

/** The one thing the app needs from a database. pg.Pool, pg.Client and PGlite all fit. */
export interface Db {
  query<T = Record<string, unknown>>(sql: string, params?: unknown[]): Promise<{ rows: T[] }>;
}

/**
 * pg config from a postgres:// URL. SSL is on when the URL asks for it
 * (sslmode=require/verify-ca/verify-full, or ssl=true); certificates are verified
 * unless sslmode=no-verify.
 */
export function pgConfig(url: string): pg.ClientConfig {
  const u = new URL(url);
  const mode = u.searchParams.get('sslmode');
  const wantsSsl = (mode !== null && mode !== 'disable' && mode !== 'allow' && mode !== 'prefer') || u.searchParams.get('ssl') === 'true';
  for (const key of ['sslmode', 'ssl', 'channel_binding', 'uselibpqcompat']) u.searchParams.delete(key);
  return {
    connectionString: u.toString(),
    ssl: wantsSsl ? { rejectUnauthorized: mode !== 'no-verify' } : undefined,
  };
}

function databaseUrl(): string {
  const url = process.env.DATABASE_URL;
  if (!url) throw new Error('DATABASE_URL is not set');
  return url;
}

let pool: pg.Pool | undefined;

/** One pool per process, created on first use and reused across serverless invocations. */
export function getPool(): pg.Pool {
  if (!pool) {
    pool = new pg.Pool({
      ...pgConfig(databaseUrl()),
      max: 5,
      idleTimeoutMillis: 10_000,
      connectionTimeoutMillis: 5_000,
    });
    pool.on('error', (err) => console.error('pg pool error', err));
  }
  return pool;
}

/** A Db that connects lazily, so routes that never touch the database work without one. */
export const poolDb: Db = {
  query: async <T>(sql: string, params?: unknown[]) => {
    const res = await getPool().query(sql, params);
    return { rows: res.rows as T[] };
  },
};

/** A single connection, for scripts that want transactions. */
export async function connectClient(): Promise<pg.Client & Db> {
  const client = new pg.Client(pgConfig(databaseUrl()));
  await client.connect();
  return client as pg.Client & Db;
}
