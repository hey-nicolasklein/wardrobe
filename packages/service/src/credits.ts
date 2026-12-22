import { randomUUID } from 'node:crypto';

import type { PipelineJobKind } from '@form/contracts';

import type { Database, DatabaseClient } from './database.js';
import { withTransaction } from './database.js';

type Queryable = Pick<Database, 'query'> | Pick<DatabaseClient, 'query'>;

// Credits charged when a pipeline job is submitted. Detection, traits, and
// proposal planning are free so onboarding and browsing never block on credits.
export const jobCreditCost: Record<PipelineJobKind, number> = {
  detect: 0,
  'shelf-image': 1,
  'classify-traits': 0,
  'propose-looks': 0,
  'generate-look': 2,
};

export const signupCredits = 40;

// Queued plus running jobs a metered account may have at once.
export const maxActiveJobsPerAccount = 5;

export class InsufficientCreditsError extends Error {
  constructor(
    readonly balance: number,
    readonly required: number,
  ) {
    super('Not enough credits for this generation.');
  }
}

export class ActiveJobLimitError extends Error {
  constructor() {
    super('Too many generations are already running.');
  }
}

export async function creditBalance(database: Queryable, accountId: string): Promise<number> {
  const result = await database.query<{ balance: string }>(
    'SELECT COALESCE(SUM(delta), 0) AS balance FROM credit_ledger WHERE account_id = $1',
    [accountId],
  );
  return Number(result.rows[0]!.balance);
}

// `tester` accounts may choose the image quality, see canChooseQuality.
export async function creditSummary(
  database: Queryable,
  accountId: string,
): Promise<{ metered: boolean; balance: number; tester: boolean }> {
  const account = await database.query<{ metered: boolean; tester: boolean }>(
    'SELECT metered, tester FROM accounts WHERE id = $1',
    [accountId],
  );
  return {
    metered: account.rows[0]?.metered ?? false,
    balance: await creditBalance(database, accountId),
    tester: account.rows[0]?.tester ?? false,
  };
}

// Credit prices assume low quality and the small look size, so only testers
// may ask for more. Everyone else is held there, also on older app builds
// that still send a stored higher preference.
export async function canChooseQuality(database: Queryable, accountId: string): Promise<boolean> {
  const account = await database.query<{ tester: boolean }>(
    'SELECT tester FROM accounts WHERE id = $1',
    [accountId],
  );
  return account.rows[0]?.tester ?? false;
}

export async function setTester(
  database: Queryable,
  accountId: string,
  tester: boolean,
): Promise<void> {
  await database.query('UPDATE accounts SET tester = $2 WHERE id = $1', [accountId, tester]);
}

export async function grantCredits(
  database: Queryable,
  input: { accountId: string; amount: number; reason: 'signup' | 'grant'; note?: string },
): Promise<void> {
  await database.query(
    `INSERT INTO credit_ledger (id, account_id, delta, reason, note) VALUES ($1, $2, $3, $4, $5)`,
    [randomUUID(), input.accountId, input.amount, input.reason, input.note ?? null],
  );
}

// Checks active job limit and charges credits atomically for a pipeline job.
// Locks the account row so concurrent submissions cannot overdraw the balance.
// Returns true if a charge was booked (so the caller knows a refund is needed on failure).
export async function chargePipelineJob(
  database: Database,
  input: {
    accountId: string;
    jobId: string;
    kind: PipelineJobKind;
    activeJobCount: number;
  },
): Promise<boolean> {
  return withTransaction(database, async (client) => {
    const account = await client.query<{ metered: boolean }>(
      'SELECT metered FROM accounts WHERE id = $1 FOR UPDATE',
      [input.accountId],
    );
    if (!account.rows[0]?.metered) return false;

    if (input.activeJobCount >= maxActiveJobsPerAccount) {
      throw new ActiveJobLimitError();
    }

    const cost = jobCreditCost[input.kind];
    if (cost === 0) return false;

    const balance = await creditBalance(client, input.accountId);
    if (balance < cost) throw new InsufficientCreditsError(balance, cost);

    await client.query(
      `INSERT INTO credit_ledger (id, account_id, delta, reason, job_id) VALUES ($1, $2, $3, 'job', $4)`,
      [randomUUID(), input.accountId, -cost, input.jobId],
    );
    return true;
  });
}

// Refunds a charged pipeline job on failure. Safe to call repeatedly thanks to
// the unique partial index on (job_id, reason).
export async function refundPipelineJob(
  database: Queryable,
  jobId: string,
): Promise<void> {
  await database.query(
    `INSERT INTO credit_ledger (id, account_id, delta, reason, job_id)
     SELECT gen_random_uuid(), charge.account_id, -charge.delta, 'refund', charge.job_id
     FROM credit_ledger charge
     WHERE charge.reason = 'job' AND charge.job_id = $1::uuid
     ON CONFLICT DO NOTHING`,
    [jobId],
  );
}

// Meters the account and books one grant (or negative grant) so the balance
// lands exactly on `balance`. Used to top up or reset test accounts.
export async function setCreditBalance(
  database: Queryable,
  input: { accountId: string; balance: number; note?: string },
): Promise<void> {
  await database.query('UPDATE accounts SET metered = true WHERE id = $1', [input.accountId]);
  const delta = input.balance - (await creditBalance(database, input.accountId));
  if (delta !== 0)
    await grantCredits(database, {
      accountId: input.accountId,
      amount: delta,
      reason: 'grant',
      note: input.note,
    });
}
