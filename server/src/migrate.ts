import { readFileSync } from 'node:fs';
import type { Db } from './db.js';

/** Runs src/schema.sql one statement at a time (it has no functions or dollar quotes). */
export async function migrate(db: Db): Promise<void> {
  const sql = readFileSync(new URL('./schema.sql', import.meta.url), 'utf8');
  const statements = sql
    .replace(/--.*$/gm, '')
    .split(';')
    .map((s) => s.trim())
    .filter(Boolean);
  for (const statement of statements) await db.query(statement);
}
