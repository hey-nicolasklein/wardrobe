import assert from 'node:assert/strict';
import test from 'node:test';

import {
  assertFixtureTarget,
  authenticateSession,
  chargePipelineJob,
  checkDependencies,
  createAccount,
  createDatabase,
  createSession,
  creditBalance,
  creditSummary,
  deleteAccount,
  fixtureCredentials,
  fixtureIds,
  generationCosts,
  InsufficientCreditsError,
  migrateDatabase,
  readDatabaseConfig,
  recordCostEvent,
  refundPipelineJob,
  resetFixtures,
  revokeSession,
  setCreditBalance,
  signInWithIdentity,
  signupCredits,
  verifyCredentials,
} from './index.js';

const runIntegration = process.env.FORM_RUN_SERVICE_INTEGRATION === 'true';

test('stateless service integration: migrations, auth, credits, refunds, costs', { skip: !runIntegration }, async () => {
  assertFixtureTarget();
  const database = createDatabase(readDatabaseConfig());
  try {
    await migrateDatabase(database);
    const health = await checkDependencies(database);
    assert.equal(health.status, 'ready');
    assert.equal(health.database, 'up');

    await resetFixtures(database);

    // Credentials + session lifecycle
    const account = await verifyCredentials(database, fixtureCredentials.populated);
    assert.equal(account?.id, fixtureIds.populatedAccount);
    const secret = 'integration-test-session-secret-at-least-32-chars';
    const created = await createSession(database, account!, secret, 3600);
    const authed = await authenticateSession(database, created.token, secret);
    assert.equal(authed?.id, fixtureIds.populatedAccount);
    await revokeSession(database, created.token, secret);
    assert.equal(await authenticateSession(database, created.token, secret), null);

    // Identity sign-in creates metered account with signup credits
    const identityAcct = await signInWithIdentity(database, {
      provider: 'dev',
      subject: 'stateless@example.test',
      email: 'stateless@example.test',
    });
    assert.ok(identityAcct);
    const summary = await creditSummary(database, identityAcct!.id);
    assert.equal(summary.metered, true);
    assert.equal(summary.balance, signupCredits);

    // Charge + refund idempotency
    await setCreditBalance(database, { accountId: identityAcct!.id, balance: 2 });
    const jobId = '11111111-1111-4111-8111-111111111111';
    const charged = await chargePipelineJob(database, {
      accountId: identityAcct!.id,
      jobId,
      kind: 'generate-look',
      activeJobCount: 0,
    });
    assert.equal(charged, true);
    assert.equal(await creditBalance(database, identityAcct!.id), 0);

    // Insufficient credits on next paid job
    await assert.rejects(
      () =>
        chargePipelineJob(database, {
          accountId: identityAcct!.id,
          jobId: '22222222-2222-4222-8222-222222222222',
          kind: 'shelf-image',
          activeJobCount: 0,
        }),
      InsufficientCreditsError,
    );

    // Refund restores balance and is idempotent
    await refundPipelineJob(database, jobId);
    await refundPipelineJob(database, jobId);
    assert.equal(await creditBalance(database, identityAcct!.id), 2);

    // Cost events
    await recordCostEvent(database, {
      accountId: identityAcct!.id,
      kind: 'look',
      costMicrounits: 42_000,
    });
    const costs = await generationCosts(database, identityAcct!.id);
    assert.equal(costs.successfulLookCount, 1);
    assert.equal(costs.lookTotalMicrounits, 42_000);

    // Account deletion cascades cleanly
    const temp = await createAccount(database, {
      email: 'delete-me@example.test',
      password: 'temporary-password-1234',
    });
    await deleteAccount(database, temp.id);
    assert.equal(
      await verifyCredentials(database, {
        email: 'delete-me@example.test',
        password: 'temporary-password-1234',
      }),
      null,
    );
  } finally {
    await database.end();
  }
});
