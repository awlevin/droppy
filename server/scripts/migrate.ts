import { connectClient } from '../src/db.js';
import { migrate } from '../src/migrate.js';

const client = await connectClient();
try {
  await migrate(client);
  console.log('migrated');
} finally {
  await client.end();
}
