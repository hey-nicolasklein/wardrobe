import assert from 'node:assert/strict';
import test from 'node:test';

import {
  assertFixtureTarget,
  checkDependencies,
  createDatabase,
  fixtureCredentials,
  migrateDatabase,
  readDatabaseConfig,
  resetFixtures,
  setTester,
  type CatalogProvider,
} from '@form/service';
import sharp from 'sharp';

import { createApp } from './app.js';

const runIntegration = process.env.FORM_RUN_SERVICE_INTEGRATION === 'true';

async function sampleJpeg(): Promise<Uint8Array> {
  const buf = await sharp({
    create: { width: 120, height: 120, channels: 3, background: { r: 200, g: 190, b: 180 } },
  })
    .jpeg()
    .toBuffer();
  return new Uint8Array(buf);
}

async function sampleKeyedShelfPng(): Promise<Buffer> {
  const svg = `<svg width="816" height="816" xmlns="http://www.w3.org/2000/svg">
    <rect width="816" height="816" fill="#00ff00"/>
    <rect x="200" y="200" width="416" height="416" fill="#24385f"/>
  </svg>`;
  return sharp(Buffer.from(svg)).png().toBuffer();
}

const stubProvider: CatalogProvider = {
  async detect() {
    return {
      requestId: 'req-1',
      detections: [
        {
          id: 'det-0123456789abcdef',
          name: 'Navy Overshirt',
          category: 'jacket',
          colors: ['navy'],
          boundingBox: { x: 100, y: 100, width: 500, height: 600 },
        },
      ],
      subject: { x: 50, y: 50, width: 800, height: 900 },
      usage: {
        inputTokens: 500,
        cachedInputTokens: 0,
        cacheWriteInputTokens: 0,
        outputTokens: 100,
        reasoningTokens: 0,
        serviceTier: 'default',
        raw: {},
      },
    };
  },
  async generate() {
    return {
      requestId: 'req-2',
      pngBytes: await sampleKeyedShelfPng(),
      usage: {
        textInputTokens: 100,
        imageInputTokens: 400,
        outputTokens: 1200,
        serviceTier: 'default',
        raw: {},
      },
    };
  },
  async planLook(input) {
    return {
      requestId: 'req-3',
      itemIds: input.candidates.slice(0, 1).map((c) => c.id),
      concept: {
        activity: 'walking outside',
        scene: 'sunny street',
        framing: 'full-body',
        mood: 'easy',
      },
    };
  },
  async classifyTraits(input) {
    return new Map(
      input.items.map((i) => [
        i.id,
        { warmth: 'mid', kind: 'overshirt', brand: null, formality: 'casual' },
      ]),
    );
  },
  async generateComposite() {
    const pngBytes = await sharp({
      create: { width: 768, height: 960, channels: 3, background: { r: 160, g: 160, b: 160 } },
    })
      .png()
      .toBuffer();
    return {
      requestId: 'req-4',
      pngBytes,
      usage: {
        textInputTokens: 100,
        imageInputTokens: 500,
        outputTokens: 1500,
        serviceTier: 'default',
        raw: {},
      },
    };
  },
};

test('stateless API integration: auth, credits, and in-memory pipeline polling', { skip: !runIntegration }, async () => {
  assertFixtureTarget();
  const database = createDatabase(readDatabaseConfig());
  try {
    await migrateDatabase(database);
    await resetFixtures(database);

    const app = createApp({
      checkReadiness: () => checkDependencies(database),
      database,
      sessionSecret: 'api-integration-test-secret-at-least-32-chars',
      provider: stubProvider,
      devSignIn: true,
    });

    // Sign in with metered fixture account
    const signIn = await app.request('/v1/auth/sign-in', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(fixtureCredentials.empty),
    });
    assert.equal(signIn.status, 200);
    const { session } = (await signIn.json()) as { session: { nativeToken: string } };
    const authHeaders = { Authorization: `Bearer ${session.nativeToken}` };

    // Credits check
    const creditsBefore = await app.request('/v1/credits', { headers: authHeaders });
    assert.equal(creditsBefore.status, 200);
    const beforeBody = (await creditsBefore.json()) as { metered: boolean; balance: number };
    assert.equal(beforeBody.metered, true);

    // Submit detect job
    const detectForm = new FormData();
    detectForm.append('photo', new File([await sampleJpeg()], 'outfit.jpg', { type: 'image/jpeg' }));
    const detectRes = await app.request('/v1/pipeline/detect', {
      method: 'POST',
      headers: authHeaders,
      body: detectForm,
    });
    assert.equal(detectRes.status, 202);
    const { jobId } = (await detectRes.json()) as { jobId: string };

    // Poll until completed
    let completed: { status: string; result?: { detections: unknown[] } } | null = null;
    for (let i = 0; i < 40; i += 1) {
      const poll = await app.request(`/v1/pipeline/jobs/${jobId}`, { headers: authHeaders });
      assert.equal(poll.status, 200);
      const body = (await poll.json()) as { status: string; result?: { detections: unknown[] } };
      if (body.status === 'completed') {
        completed = body;
        break;
      }
      await new Promise((r) => setTimeout(r, 15));
    }
    assert.ok(completed);
    assert.equal(completed!.result!.detections.length, 1);

    // Second fetch returns 404 (evicted from RAM on read)
    const afterEvict = await app.request(`/v1/pipeline/jobs/${jobId}`, { headers: authHeaders });
    assert.equal(afterEvict.status, 404);
  } finally {
    await database.end();
  }
});

test('RevenueCat webhook books purchased credits once per event', { skip: !runIntegration }, async () => {
  assertFixtureTarget();
  const database = createDatabase(readDatabaseConfig());
  try {
    await migrateDatabase(database);
    await resetFixtures(database);
    const app = createApp({
      checkReadiness: () => checkDependencies(database),
      database,
      sessionSecret: 'api-integration-test-secret-at-least-32-chars',
      revenueCat: { webhookAuth: 'Bearer webhook-secret', grantSandbox: false },
    });

    const signIn = await app.request('/v1/auth/sign-in', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(fixtureCredentials.empty),
    });
    const { session } = (await signIn.json()) as {
      session: { accountId: string; nativeToken: string };
    };
    const balance = async () => {
      const response = await app.request('/v1/credits', {
        headers: { Authorization: `Bearer ${session.nativeToken}` },
      });
      return ((await response.json()) as { balance: number }).balance;
    };
    const send = (event: Record<string, unknown>, auth = 'Bearer webhook-secret') =>
      app.request('/v1/billing/revenuecat', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: auth },
        body: JSON.stringify({ api_version: '1.0', event }),
      });
    const purchase = {
      id: 'evt-pack-1',
      type: 'NON_RENEWING_PURCHASE',
      product_id: 'form_credits_100',
      app_user_id: session.accountId,
      environment: 'PRODUCTION',
    };
    const start = await balance();

    assert.equal((await send(purchase, 'Bearer wrong')).status, 401);
    assert.equal(await balance(), start);

    assert.equal((await send(purchase)).status, 200);
    assert.equal(await balance(), start + 100);

    // RevenueCat retries deliver the same event ID again.
    assert.deepEqual(await (await send(purchase)).json(), { booked: false, reason: 'duplicate' });
    assert.equal(await balance(), start + 100);

    // A renewal books the monthly allowance; the purchase may arrive under an
    // anonymous ID with our account ID among the aliases.
    await send({
      id: 'evt-renewal-1',
      type: 'RENEWAL',
      product_id: 'form_pro_monthly',
      app_user_id: '$RCAnonymousID:abc',
      aliases: ['$RCAnonymousID:abc', session.accountId],
      environment: 'PRODUCTION',
    });
    assert.equal(await balance(), start + 250);

    // Sandbox purchases, cancellations and unknown products book nothing.
    for (const event of [
      { ...purchase, id: 'evt-sandbox', environment: 'SANDBOX' },
      { ...purchase, id: 'evt-cancel', type: 'CANCELLATION' },
      { ...purchase, id: 'evt-unknown', product_id: 'form_other' },
    ]) {
      assert.equal((await send(event)).status, 200);
    }
    assert.equal(await balance(), start + 250);
  } finally {
    await database.end();
  }
});

test('only testers get the image quality they ask for', { skip: !runIntegration }, async () => {
  assertFixtureTarget();
  const database = createDatabase(readDatabaseConfig());
  try {
    await migrateDatabase(database);
    await resetFixtures(database);
    const app = createApp({
      checkReadiness: () => checkDependencies(database),
      database,
      sessionSecret: 'api-integration-test-secret-at-least-32-chars',
      provider: stubProvider,
    });
    const signIn = await app.request('/v1/auth/sign-in', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(fixtureCredentials.empty),
    });
    const { session } = (await signIn.json()) as {
      session: { accountId: string; nativeToken: string };
    };
    const headers = { Authorization: `Bearer ${session.nativeToken}` };

    const generatedQuality = async () => {
      const form = new FormData();
      form.append('photo', new File([await sampleJpeg()], 'shirt.jpg', { type: 'image/jpeg' }));
      form.append(
        'payload',
        JSON.stringify({
          metadata: { name: 'Shirt', category: 'top', colors: ['navy'], notes: null },
          quality: 'high',
        }),
      );
      const submit = await app.request('/v1/pipeline/shelf-image', {
        method: 'POST',
        headers,
        body: form,
      });
      assert.equal(submit.status, 202);
      const { jobId } = (await submit.json()) as { jobId: string };
      for (let i = 0; i < 80; i += 1) {
        const poll = await app.request(`/v1/pipeline/jobs/${jobId}`, { headers });
        const body = (await poll.json()) as { status: string; result?: { quality: string } };
        if (body.status === 'completed') return body.result!.quality;
        assert.notEqual(body.status, 'failed');
        await new Promise((r) => setTimeout(r, 15));
      }
      throw new Error('Shelf image never completed.');
    };

    const credits = async () =>
      ((await (await app.request('/v1/credits', { headers })).json()) as { tester: boolean })
        .tester;

    assert.equal(await credits(), false);
    assert.equal(await generatedQuality(), 'low');

    await setTester(database, session.accountId, true);
    assert.equal(await credits(), true);
    assert.equal(await generatedQuality(), 'high');
  } finally {
    await database.end();
  }
});
