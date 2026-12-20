// Vercel entry (Node.js runtime). vercel.json rewrites every path here; the
// function may see either the original URL (/v1/...) or the rewritten one
// (/api/v1/...), so strip the /api prefix before routing.
import { handle } from '@hono/vercel';
import { createApp } from '../src/app.js';
import { poolDb } from '../src/db.js';

export const config = { runtime: 'nodejs' };

const honoHandler = handle(createApp(poolDb));

function handler(req: Request): Response | Promise<Response> {
  const url = new URL(req.url);
  if (url.pathname === '/api' || url.pathname.startsWith('/api/')) {
    url.pathname = url.pathname.slice(4) || '/';
    url.searchParams.delete('route');
    url.searchParams.delete('...route');
    return honoHandler(new Request(url, req));
  }
  return honoHandler(req);
}

export const GET = handler;
export const HEAD = handler;
export const POST = handler;
export const OPTIONS = handler;
