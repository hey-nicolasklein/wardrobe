import assert from 'node:assert/strict';
import test from 'node:test';

import { databaseConfigSchema } from './config.js';

test('parses valid Postgres DATABASE_URL', () => {
  const config = databaseConfigSchema.parse({
    DATABASE_URL: 'postgresql://form:secret@localhost:55432/form',
  });
  assert.equal(config.DATABASE_URL, 'postgresql://form:secret@localhost:55432/form');
});

test('rejects invalid DATABASE_URL', () => {
  assert.equal(databaseConfigSchema.safeParse({ DATABASE_URL: 'not-a-url' }).success, false);
});
