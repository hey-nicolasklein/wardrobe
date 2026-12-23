import { databaseConfigSchema, defaultCatalogPricing } from '@form/service';
import { z } from 'zod';

export const apiConfigSchema = z.object({
  ...databaseConfigSchema.shape,
  API_HOST: z.string().min(1).default('0.0.0.0'),
  API_PORT: z.coerce.number().int().min(1).max(65535).default(4143),
  SESSION_SECRET: z.string().min(32),
  SESSION_LIFETIME_SECONDS: z.coerce.number().int().min(300).default(2_592_000),
  OPENAI_API_KEY: z.string().min(1),
  OPENAI_API_BASE_URL: z.url().default('https://api.openai.com/v1'),
  OPENAI_DETECTION_MODEL: z.string().min(1).default('gpt-5.6-luna'),
  OPENAI_REQUEST_TIMEOUT_MS: z.coerce.number().int().min(1_000).default(180_000),
  OPENAI_PRICING_EFFECTIVE_DATE: z.iso.date().default(defaultCatalogPricing.effectiveDate),
  OPENAI_IMAGE_TEXT_INPUT_RATE_MICRODOLLARS_PER_MILLION: z.coerce
    .number()
    .int()
    .positive()
    .default(defaultCatalogPricing.textInputPerMillionMicrounits),
  OPENAI_IMAGE_INPUT_RATE_MICRODOLLARS_PER_MILLION: z.coerce
    .number()
    .int()
    .positive()
    .default(defaultCatalogPricing.imageInputPerMillionMicrounits),
  OPENAI_IMAGE_OUTPUT_RATE_MICRODOLLARS_PER_MILLION: z.coerce
    .number()
    .int()
    .positive()
    .default(defaultCatalogPricing.imageOutputPerMillionMicrounits),
  OPENAI_DETECTION_INPUT_RATE_MICRODOLLARS_PER_MILLION: z.coerce
    .number()
    .int()
    .positive()
    .default(defaultCatalogPricing.detectionInputPerMillionMicrounits),
  OPENAI_DETECTION_CACHED_INPUT_RATE_MICRODOLLARS_PER_MILLION: z.coerce
    .number()
    .int()
    .nonnegative()
    .default(defaultCatalogPricing.detectionCachedInputPerMillionMicrounits),
  OPENAI_DETECTION_CACHE_WRITE_RATE_MICRODOLLARS_PER_MILLION: z.coerce
    .number()
    .int()
    .nonnegative()
    .default(defaultCatalogPricing.detectionCacheWriteInputPerMillionMicrounits),
  OPENAI_DETECTION_OUTPUT_RATE_MICRODOLLARS_PER_MILLION: z.coerce
    .number()
    .int()
    .positive()
    .default(defaultCatalogPricing.detectionOutputPerMillionMicrounits),
  // Comma-separated client IDs accepted as ID token audiences.
  APPLE_CLIENT_IDS: z.string().default(''),
  GOOGLE_CLIENT_IDS: z.string().default(''),
  // The domain passkeys are bound to. Empty turns passkey sign-in off.
  PASSKEY_RP_ID: z.string().default(''),
  PASSKEY_RP_NAME: z.string().min(1).default('FORM'),
  // Comma-separated origins passkey ceremonies may come from. Empty means
  // https://<PASSKEY_RP_ID> only, which covers iOS. Android adds one
  // android:apk-key-hash:<base64url SHA-256> entry per signing key.
  PASSKEY_ORIGINS: z.string().default(''),
  // Password-free sign-in for any email. Never enable outside local development.
  DEV_SIGN_IN: z.stringbool().default(false),
  // The Authorization header value set on the RevenueCat webhook. Empty turns
  // POST /v1/billing/revenuecat off.
  REVENUECAT_WEBHOOK_AUTH: z.string().default(''),
  // Book credits for sandbox (TestFlight, Xcode) purchases. Testers pay
  // nothing for those, so keep it off except while testing the purchase flow.
  REVENUECAT_SANDBOX_CREDITS: z.stringbool().default(false),
});

export type ApiConfig = z.infer<typeof apiConfigSchema>;

export function readApiConfig(environment: NodeJS.ProcessEnv = process.env): ApiConfig {
  return apiConfigSchema.parse(environment);
}
