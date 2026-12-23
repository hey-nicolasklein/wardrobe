import { hashPassword } from './auth.js';
import { signupCredits } from './credits.js';
import type { Database } from './database.js';
import { withTransaction } from './database.js';

export const fixtureIds = {
  populatedAccount: '10000000-0000-4000-8000-000000000001',
  emptyAccount: '10000000-0000-4000-8000-000000000002',
} as const;

export const fixtureCredentials = {
  populated: { email: 'test@example.test', password: 'test' },
  empty: { email: 'empty@example.test', password: 'empty-fixture-password' },
} as const;

// resetFixtures TRUNCATEs auth & ledger tables. Refuse any database whose name
// does not end in `_fixtures` so dev or production databases can never be wiped.
export function assertFixtureTarget(environment: NodeJS.ProcessEnv = process.env): void {
  const databaseName = new URL(
    environment.DATABASE_URL ?? 'postgresql://invalid/none',
  ).pathname.slice(1);
  if (!databaseName.endsWith('_fixtures'))
    throw new Error(
      `Refusing to reset fixtures against database "${databaseName}": the name must end in "_fixtures". ` +
        'Point DATABASE_URL at the disposable fixture database (see .env.services.example).',
    );
}

export async function resetFixtures(database: Database): Promise<void> {
  assertFixtureTarget();
  const timestamp = new Date('2026-01-15T12:00:00.000Z');
  const [populatedPasswordHash, emptyPasswordHash] = await Promise.all([
    hashPassword(fixtureCredentials.populated.password),
    hashPassword(fixtureCredentials.empty.password),
  ]);
  await withTransaction(database, async (client) => {
    await client.query(`
      TRUNCATE TABLE
        generation_cost_events, credit_ledger, account_identities, passkey_credentials,
        passkey_challenges, sessions, accounts
      CASCADE
    `);

    await client.query(
      `INSERT INTO accounts (id, email, password_hash, metered, created_at) VALUES
        ($1, $3, $4, false, $7),
        ($2, $5, $6, true, $7)`,
      [
        fixtureIds.populatedAccount,
        fixtureIds.emptyAccount,
        fixtureCredentials.populated.email,
        populatedPasswordHash,
        fixtureCredentials.empty.email,
        emptyPasswordHash,
        timestamp,
      ],
    );

    await client.query(
      `INSERT INTO credit_ledger (id, account_id, delta, reason, created_at)
       VALUES (gen_random_uuid(), $1, $2, 'signup', $3)`,
      [fixtureIds.emptyAccount, signupCredits, timestamp],
    );
  });
}
