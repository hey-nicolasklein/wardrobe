import assert from 'node:assert/strict';
import test from 'node:test';

import sharp from 'sharp';

import {
  CatalogProviderError,
  type CatalogProvider,
  type DetectionProviderResult,
  type GenerationProviderResult,
  type LookPlanResult,
} from './catalog-provider.js';
import { InsufficientCreditsError } from './credits.js';
import type { Database, DatabaseClient } from './database.js';
import { PipelineManager } from './pipeline.js';

async function sampleJpeg(): Promise<Buffer> {
  return sharp({
    create: { width: 200, height: 200, channels: 3, background: { r: 220, g: 210, b: 200 } },
  })
    .jpeg()
    .toBuffer();
}

async function sampleKeyedShelfPng(): Promise<Buffer> {
  const svg = `<svg width="816" height="816" xmlns="http://www.w3.org/2000/svg">
    <rect width="816" height="816" fill="#00ff00"/>
    <rect x="200" y="200" width="416" height="416" fill="#24385f"/>
  </svg>`;
  return sharp(Buffer.from(svg)).png().toBuffer();
}

async function sampleLookPng(): Promise<Buffer> {
  return sharp({
    create: { width: 768, height: 960, channels: 3, background: { r: 180, g: 170, b: 160 } },
  })
    .png()
    .toBuffer();
}

// Lightweight in-memory DB double supporting credit ledger + cost events.
function fakeDatabase(initialCredits = 10, metered = true) {
  let balance = initialCredits;
  const charges = new Map<string, number>();
  const refunds = new Set<string>();
  const costEvents: Array<{ kind: string; costMicrounits: number }> = [];

  const query = async (sql: string, params: unknown[] = []) => {
    if (sql.includes('SELECT metered FROM accounts')) {
      return { rows: [{ metered }], rowCount: 1 };
    }
    if (sql.includes('SUM(delta)')) {
      return { rows: [{ balance: String(balance) }], rowCount: 1 };
    }
    if (sql.includes("VALUES ($1, $2, $3, 'job', $4)")) {
      const delta = Number(params[2]);
      const jobId = String(params[3]);
      balance += delta;
      charges.set(jobId, -delta);
      return { rows: [], rowCount: 1 };
    }
    if (sql.includes("'refund'")) {
      const jobId = String(params[0]);
      const charged = charges.get(jobId);
      if (charged && !refunds.has(jobId)) {
        refunds.add(jobId);
        balance += charged;
      }
      return { rows: [], rowCount: 1 };
    }
    if (sql.includes('INSERT INTO generation_cost_events')) {
      costEvents.push({ kind: String(params[2]), costMicrounits: Number(params[3]) });
      return { rows: [], rowCount: 1 };
    }
    return { rows: [], rowCount: 0 };
  };

  const client = {
    query,
    release: () => {},
  } as unknown as DatabaseClient;

  const database = {
    query,
    connect: async () => client,
  } as unknown as Database;

  return {
    database,
    getBalance: () => balance,
    getCostEvents: () => costEvents,
  };
}

function fakeProvider(overrides: Partial<CatalogProvider> = {}): CatalogProvider {
  return {
    async detect(): Promise<DetectionProviderResult> {
      return {
        requestId: 'req-detect-1',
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
          inputTokens: 1000,
          cachedInputTokens: 0,
          cacheWriteInputTokens: 0,
          outputTokens: 200,
          reasoningTokens: 0,
          serviceTier: 'default',
          raw: {},
        },
      };
    },
    async generate(): Promise<GenerationProviderResult> {
      return {
        requestId: 'req-shelf-1',
        pngBytes: await sampleKeyedShelfPng(),
        usage: {
          textInputTokens: 100,
          imageInputTokens: 500,
          outputTokens: 1500,
          serviceTier: 'default',
          raw: {},
        },
      };
    },
    async planLook(input): Promise<LookPlanResult> {
      return {
        requestId: 'req-plan-1',
        itemIds: input.candidates.slice(0, 2).map((c) => c.id),
        concept: {
          activity: 'walking down a side street',
          scene: 'quiet city corner',
          framing: 'full-body',
          mood: 'relaxed',
          shot: input.shots?.[0]?.id,
        },
      };
    },
    async classifyTraits(input) {
      return new Map(
        input.items.map((item) => [
          item.id,
          { warmth: 'mid', kind: 'overshirt', brand: null, formality: 'casual' },
        ]),
      );
    },
    async generateComposite(): Promise<GenerationProviderResult> {
      return {
        requestId: 'req-look-1',
        pngBytes: await sampleLookPng(),
        usage: {
          textInputTokens: 200,
          imageInputTokens: 1000,
          outputTokens: 2000,
          serviceTier: 'default',
          raw: {},
        },
      };
    },
    ...overrides,
  };
}

async function waitForJob(manager: PipelineManager, accountId: string, jobId: string) {
  for (let i = 0; i < 50; i += 1) {
    const status = manager.getJob(accountId, jobId);
    if (!status) throw new Error('Job disappeared unexpectedly');
    if (status.status === 'completed' || status.status === 'failed') return status;
    await new Promise((r) => setTimeout(r, 15));
  }
  throw new Error('Timed out waiting for job');
}

test('detect job runs in memory, returns detections, and evicts on fetch', async () => {
  const { database, getBalance } = fakeDatabase(10);
  const manager = new PipelineManager(database, fakeProvider(), undefined, {
    sweepIntervalMs: 0,
  });

  const jobId = await manager.submitDetect('acct-1', await sampleJpeg());
  // Scoped to authenticated account.
  assert.equal(manager.getJob('acct-other', jobId), null);

  const done = await waitForJob(manager, 'acct-1', jobId);
  assert.equal(done.status, 'completed');
  assert.equal(getBalance(), 10); // detection is free
  const result = done.result as { detections: unknown[]; subjectBox: unknown };
  assert.equal(result.detections.length, 1);
  assert.ok(result.subjectBox);

  // Result stays replayable during grace window until acknowledged via ackJob.
  assert.equal(manager.getJob('acct-1', jobId)?.status, 'completed');
  assert.equal(manager.ackJob('acct-1', jobId), true);
  assert.equal(manager.getJob('acct-1', jobId), null);
});

test('shelf-image job charges 1 credit, keys chroma, produces preview WebP and traits', async () => {
  const { database, getBalance } = fakeDatabase(5);
  const manager = new PipelineManager(database, fakeProvider(), undefined, {
    sweepIntervalMs: 0,
  });

  const jobId = await manager.submitShelfImage('acct-1', {
    photoBytes: await sampleJpeg(),
    payload: {
      metadata: { name: 'Navy Overshirt', category: 'jacket', colors: ['navy'], notes: null },
      boundingBox: { x: 100, y: 100, width: 500, height: 500 },
      quality: 'low',
      size: '816x816',
      feedback: null,
    },
  });
  assert.equal(getBalance(), 4);

  const done = await waitForJob(manager, 'acct-1', jobId);
  assert.equal(done.status, 'completed');
  const result = done.result as {
    transparentPngBase64: string;
    previewWebpBase64: string;
    traits: { kind: string } | null;
  };
  assert.ok(Buffer.from(result.transparentPngBase64, 'base64').byteLength > 0);
  assert.ok(Buffer.from(result.previewWebpBase64, 'base64').byteLength > 0);
  assert.equal(result.traits?.kind, 'overshirt');
});

test('failed paid job refunds credits automatically', async () => {
  const { database, getBalance } = fakeDatabase(5);
  const manager = new PipelineManager(
    database,
    fakeProvider({
      async generate() {
        throw new CatalogProviderError('moderation', 'Blocked by safety filter.', false);
      },
    }),
    undefined,
    { sweepIntervalMs: 0 },
  );

  const jobId = await manager.submitShelfImage('acct-1', {
    photoBytes: await sampleJpeg(),
    payload: {
      metadata: { name: 'Navy Overshirt', category: 'jacket', colors: ['navy'], notes: null },
      boundingBox: null,
      quality: 'low',
      size: '816x816',
      feedback: null,
    },
  });
  assert.equal(getBalance(), 4);

  const done = await waitForJob(manager, 'acct-1', jobId);
  assert.equal(done.status, 'failed');
  assert.equal(done.error.category, 'moderation');
  assert.equal(getBalance(), 5); // refunded!
});

test('insufficient credits blocks paid job submission', async () => {
  const { database } = fakeDatabase(1);
  const manager = new PipelineManager(database, fakeProvider(), undefined, {
    sweepIntervalMs: 0,
  });

  await assert.rejects(
    () =>
      manager.submitGenerateLook('acct-1', {
        payload: {
          mode: 'try-on',
          garments: [{ id: 'g1', name: 'Tee', category: 'top', colors: ['white'] }],
          quality: 'low',
          size: '768x960',
          style: 'candid',
          completion: 'wardrobe',
          occasion: null,
          identityNote: null,
          concept: null,
          preserveComposition: false,
          reshoot: false,
          excludeShot: null,
          shotWeights: [],
          recentLooks: [],
          categories: [],
        },
        basePhotoBytes: Buffer.alloc(16),
        garmentImages: [{ shelf: Buffer.alloc(16), original: Buffer.alloc(16) }],
      }),
    InsufficientCreditsError,
  );
});

test('generate-look charges 2 credits and returns PNG + feed WebP', async () => {
  const { database, getBalance } = fakeDatabase(10);
  const manager = new PipelineManager(database, fakeProvider(), undefined, {
    sweepIntervalMs: 0,
  });
  const img = await sampleJpeg();

  const jobId = await manager.submitGenerateLook('acct-1', {
    payload: {
      mode: 'inspiration',
      garments: [{ id: 'g1', name: 'White Tee', category: 'top', colors: ['white'] }],
      quality: 'low',
      size: '768x960',
      style: 'candid',
      completion: 'wardrobe',
      occasion: 'casual',
      identityNote: null,
      concept: null,
      preserveComposition: false,
      reshoot: false,
      excludeShot: null,
      shotWeights: [],
      recentLooks: [],
      categories: [],
    },
    characterSheetBytes: img,
    garmentImages: [{ shelf: img, original: img }],
  });
  assert.equal(getBalance(), 8);

  const done = await waitForJob(manager, 'acct-1', jobId);
  assert.equal(done.status, 'completed');
  const result = done.result as {
    pngBase64: string;
    feedWebpBase64: string;
    width: number;
    height: number;
    concept: { activity: string } | null;
  };
  assert.equal(result.width, 768);
  assert.equal(result.height, 960);
  assert.ok(Buffer.from(result.pngBase64, 'base64').byteLength > 0);
  assert.ok(Buffer.from(result.feedWebpBase64, 'base64').byteLength > 0);
  assert.equal(result.concept?.activity, 'walking down a side street');
});
