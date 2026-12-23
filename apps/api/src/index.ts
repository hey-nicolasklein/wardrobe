import { shutdownTracing } from './instrumentation.js';

import { serve } from '@hono/node-server';
import {
  checkDependencies,
  createDatabase,
  createIdentityTokenVerifier,
  createOpenAIOutfitRanker,
  migrateDatabase,
  OpenAICatalogProvider,
  PipelineManager,
} from '@form/service';

import { createApp } from './app.js';
import { readApiConfig } from './config.js';
import { tracedOutfitRanker } from './tracing.js';

const config = readApiConfig();

// Splits a comma-separated config value.
function clientIds(value: string): string[] {
  return value
    .split(',')
    .map((id) => id.trim())
    .filter(Boolean);
}

const database = createDatabase(config);
await migrateDatabase(database);

const provider = new OpenAICatalogProvider(config.OPENAI_API_KEY, config.OPENAI_API_BASE_URL);
const outfitRanker = tracedOutfitRanker(
  createOpenAIOutfitRanker(config.OPENAI_API_KEY, config.OPENAI_API_BASE_URL),
);

const pipeline = new PipelineManager(database, provider, outfitRanker, {
  detectionModel: config.OPENAI_DETECTION_MODEL,
  requestTimeoutMs: config.OPENAI_REQUEST_TIMEOUT_MS,
  pricing: {
    effectiveDate: config.OPENAI_PRICING_EFFECTIVE_DATE,
    textInputPerMillionMicrounits: config.OPENAI_IMAGE_TEXT_INPUT_RATE_MICRODOLLARS_PER_MILLION,
    imageInputPerMillionMicrounits: config.OPENAI_IMAGE_INPUT_RATE_MICRODOLLARS_PER_MILLION,
    imageOutputPerMillionMicrounits: config.OPENAI_IMAGE_OUTPUT_RATE_MICRODOLLARS_PER_MILLION,
    detectionInputPerMillionMicrounits: config.OPENAI_DETECTION_INPUT_RATE_MICRODOLLARS_PER_MILLION,
    detectionCachedInputPerMillionMicrounits:
      config.OPENAI_DETECTION_CACHED_INPUT_RATE_MICRODOLLARS_PER_MILLION,
    detectionCacheWriteInputPerMillionMicrounits:
      config.OPENAI_DETECTION_CACHE_WRITE_RATE_MICRODOLLARS_PER_MILLION,
    detectionOutputPerMillionMicrounits:
      config.OPENAI_DETECTION_OUTPUT_RATE_MICRODOLLARS_PER_MILLION,
  },
});

const app = createApp({
  checkReadiness: () => checkDependencies(database),
  database,
  sessionSecret: config.SESSION_SECRET,
  sessionLifetimeSeconds: config.SESSION_LIFETIME_SECONDS,
  pipeline,
  identityVerifier: createIdentityTokenVerifier({
    apple: clientIds(config.APPLE_CLIENT_IDS),
    google: clientIds(config.GOOGLE_CLIENT_IDS),
  }),
  passkeys: config.PASSKEY_RP_ID
    ? {
        rpId: config.PASSKEY_RP_ID,
        rpName: config.PASSKEY_RP_NAME,
        origins: config.PASSKEY_ORIGINS
          ? clientIds(config.PASSKEY_ORIGINS)
          : [`https://${config.PASSKEY_RP_ID}`],
      }
    : undefined,
  devSignIn: config.DEV_SIGN_IN,
  revenueCat: {
    webhookAuth: config.REVENUECAT_WEBHOOK_AUTH,
    grantSandbox: config.REVENUECAT_SANDBOX_CREDITS,
  },
});

if (config.DEV_SIGN_IN)
  console.warn('DEV_SIGN_IN is on: any email can sign in without a password.');

const server = serve({
  fetch: app.fetch,
  hostname: config.API_HOST,
  port: config.API_PORT,
});

console.log(`FORM API listening on http://${config.API_HOST}:${config.API_PORT}`);

let stopping = false;
async function stop(): Promise<void> {
  if (stopping) return;
  stopping = true;
  server.close();
  await pipeline.shutdown();
  await database.end();
  await shutdownTracing();
}

process.once('SIGINT', () => void stop());
process.once('SIGTERM', () => void stop());
