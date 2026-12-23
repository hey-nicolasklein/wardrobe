import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, randomBytes, sign } from 'node:crypto';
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
import { isoCBOR } from '@simplewebauthn/server/helpers';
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

// A passkey in memory: answers WebAuthn ceremonies the way a phone's password
// manager does, with an ES256 key and no attestation.
function softwarePasskey(rpId: string) {
  const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const jwk = publicKey.export({ format: 'jwk' });
  const credentialId = randomBytes(16);
  const rpIdHash = createHash('sha256').update(rpId).digest();
  const b64 = (bytes: Uint8Array) => Buffer.from(bytes).toString('base64url');
  const clientData = (type: string, challenge: string, origin: string) =>
    Buffer.from(JSON.stringify({ type, challenge, origin }));
  let counter = 0;
  const header = (flags: number) => {
    const count = Buffer.alloc(4);
    count.writeUInt32BE(counter);
    return Buffer.concat([rpIdHash, Buffer.from([flags]), count]);
  };
  // User present, user verified.
  const presentAndVerified = 0x01 | 0x04;

  return {
    id: b64(credentialId),
    register(challenge: string, origin: string) {
      const coseKey = isoCBOR.encode(
        new Map<number, number | Uint8Array>([
          [1, 2], // EC2
          [3, -7], // ES256
          [-1, 1], // P-256
          [-2, Buffer.from(jwk.x!, 'base64url')],
          [-3, Buffer.from(jwk.y!, 'base64url')],
        ]),
      );
      const idLength = Buffer.alloc(2);
      idLength.writeUInt16BE(credentialId.length);
      const authData = Buffer.concat([
        header(presentAndVerified | 0x40), // attested credential data follows
        Buffer.alloc(16), // AAGUID
        idLength,
        credentialId,
        coseKey,
      ]);
      const attestationObject = isoCBOR.encode(
        new Map<string, unknown>([
          ['fmt', 'none'],
          ['attStmt', new Map()],
          ['authData', authData],
        ]) as Parameters<typeof isoCBOR.encode>[0],
      );
      return {
        id: b64(credentialId),
        rawId: b64(credentialId),
        type: 'public-key',
        response: {
          clientDataJSON: b64(clientData('webauthn.create', challenge, origin)),
          attestationObject: b64(attestationObject),
          transports: ['internal', 'hybrid'],
        },
        clientExtensionResults: {},
      };
    },
    assert(challenge: string, origin: string) {
      counter += 1;
      const authData = header(presentAndVerified);
      const clientDataJSON = clientData('webauthn.get', challenge, origin);
      const signature = sign(
        'sha256',
        Buffer.concat([authData, createHash('sha256').update(clientDataJSON).digest()]),
        privateKey,
      );
      return {
        id: b64(credentialId),
        rawId: b64(credentialId),
        type: 'public-key',
        response: {
          clientDataJSON: b64(clientDataJSON),
          authenticatorData: b64(authData),
          signature: b64(signature),
        },
        clientExtensionResults: {},
      };
    },
  };
}

test('passkey accounts: sign up, sign in, single-use challenges, delete', { skip: !runIntegration }, async () => {
  assertFixtureTarget();
  const database = createDatabase(readDatabaseConfig());
  try {
    await migrateDatabase(database);
    await resetFixtures(database);
    const rpId = 'form.test';
    const origin = `https://${rpId}`;
    const app = createApp({
      checkReadiness: () => checkDependencies(database),
      database,
      sessionSecret: 'api-integration-test-secret-at-least-32-chars',
      passkeys: { rpId, rpName: 'FORM', origins: [origin] },
    });
    const post = (path: string, body?: unknown, token?: string) =>
      app.request(path, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          ...(token ? { Authorization: `Bearer ${token}` } : {}),
        },
        body: body === undefined ? undefined : JSON.stringify(body),
      });
    type Ceremony = { challengeId: string; options: { challenge: string; rp?: { id: string } } };
    type SignedIn = { session: { accountId: string; email: string | null; nativeToken: string } };
    const passkey = softwarePasskey(rpId);

    const registration = (await (await post('/v1/auth/passkey/register/options')).json()) as Ceremony;
    assert.equal(registration.options.rp?.id, rpId);
    const registerBody = {
      challengeId: registration.challengeId,
      response: passkey.register(registration.options.challenge, origin),
    };
    const registered = await post('/v1/auth/passkey/register', registerBody);
    assert.equal(registered.status, 200);
    const { session } = (await registered.json()) as SignedIn;
    assert.equal(session.email, null);

    const credits = await app.request('/v1/credits', {
      headers: { Authorization: `Bearer ${session.nativeToken}` },
    });
    assert.deepEqual(await credits.json(), { metered: true, balance: 40, tester: false });

    // A challenge answers one ceremony only.
    assert.equal((await post('/v1/auth/passkey/register', registerBody)).status, 401);

    const signIn = async (answerOrigin = origin) => {
      const ceremony = (await (await post('/v1/auth/passkey/sign-in/options')).json()) as Ceremony;
      return post('/v1/auth/passkey/sign-in', {
        challengeId: ceremony.challengeId,
        response: passkey.assert(ceremony.options.challenge, answerOrigin),
      });
    };
    const signedIn = await signIn();
    assert.equal(signedIn.status, 200);
    assert.equal(((await signedIn.json()) as SignedIn).session.accountId, session.accountId);

    assert.equal((await signIn('https://evil.test')).status, 401);

    const deleted = await app.request('/v1/account', {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${session.nativeToken}` },
    });
    assert.equal(deleted.status, 204);
    assert.equal((await signIn()).status, 401);
  } finally {
    await database.end();
  }
});
