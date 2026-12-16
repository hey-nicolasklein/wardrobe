import {
  createDatabase,
  migrateDatabase,
  readDatabaseConfig,
} from '../index.js';
import { assertFixtureTarget, resetFixtures } from '../fixtures.js';

if (process.env.FIXTURE_RESET_ALLOWED !== 'true') {
  throw new Error('Refusing to reset fixtures unless FIXTURE_RESET_ALLOWED=true.');
}

assertFixtureTarget();

const localHostnames = new Set(['localhost', '127.0.0.1', '::1', 'postgres']);
const databaseUrl = new URL(process.env.DATABASE_URL ?? '');
if (!localHostnames.has(databaseUrl.hostname)) {
  throw new Error('Fixture reset is restricted to local database hosts.');
}

const database = createDatabase(readDatabaseConfig());
try {
  await migrateDatabase(database);
  await resetFixtures(database);
  console.log('Reset deterministic fixtures for test@example.test and empty@example.test.');
} finally {
  await database.end();
}
