// Local server: `npm run dev` (needs DATABASE_URL; PORT defaults to 8787).
import { serve } from '@hono/node-server';
import { createApp } from './app.js';
import { poolDb } from './db.js';

const port = Number(process.env.PORT ?? 8787);
serve({ fetch: createApp(poolDb).fetch, port }, (info) => {
  console.log(`droppy server listening on http://localhost:${info.port}`);
});
