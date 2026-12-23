import { timingSafeEqual } from 'node:crypto';

import {
  contractVersion,
  devSignInRequestSchema,
  identitySignInRequestSchema,
  passkeyRegistrationRequestSchema,
  passkeySignInRequestSchema,
  pipelineClassifyTraitsPayloadSchema,
  pipelineGenerateLookPayloadSchema,
  pipelineProposeLooksRequestSchema,
  pipelineShelfImagePayloadSchema,
  signInRequestSchema,
  type ApiError,
} from '@form/contracts';
import {
  ActiveJobLimitError,
  authenticateSession,
  bookStoreEvent,
  canChooseQuality,
  createSession,
  creditSummary,
  deleteAccount,
  finishPasskeyRegistration,
  finishPasskeySignIn,
  generationCosts,
  InsufficientCreditsError,
  PipelineManager,
  revokeSession,
  signInWithIdentity,
  startPasskeyRegistration,
  startPasskeySignIn,
  verifyCredentials,
  type AuthenticatedAccount,
  type CatalogProvider,
  type Database,
  type DependencyHealth,
  type IdentityTokenVerifier,
  type OutfitRanker,
  type PasskeyConfig,
  type PipelineConfig,
  type RegistrationResponseJSON,
  type SessionRecord,
} from '@form/service';
import { Hono, type Context } from 'hono';
import { z } from 'zod';

import { RateLimiter } from './rate-limit.js';

export type ReadinessCheck = () => Promise<DependencyHealth>;

export type AppDependencies = {
  checkReadiness: ReadinessCheck;
  database?: Database;
  sessionSecret?: string;
  sessionLifetimeSeconds?: number;
  provider?: CatalogProvider;
  pipeline?: PipelineManager;
  pipelineConfig?: PipelineConfig;
  outfitRanker?: OutfitRanker;
  identityVerifier?: IdentityTokenVerifier;
  // Enables /v1/auth/passkey/*. Passkey accounts have no email.
  passkeys?: PasskeyConfig;
  // Enables POST /v1/auth/dev, which signs in any email without a password.
  // Local development only.
  devSignIn?: boolean;
  // Enables POST /v1/billing/revenuecat. RevenueCat sends this value as the
  // Authorization header of every webhook call.
  revenueCat?: { webhookAuth: string; grantSandbox: boolean };
};

const revenueCatWebhookSchema = z.object({
  event: z
    .object({
      id: z.string().min(1).max(200),
      type: z.string().min(1).max(64),
      product_id: z.string().max(200).nullish(),
      app_user_id: z.string().max(200).nullish(),
      original_app_user_id: z.string().max(200).nullish(),
      aliases: z.array(z.string().max(200)).max(50).nullish(),
      environment: z.string().max(32).nullish(),
    })
    .loose(),
});

function sameSecret(given: string | undefined, expected: string): boolean {
  if (!given) return false;
  const a = Buffer.from(given);
  const b = Buffer.from(expected);
  return a.length === b.length && timingSafeEqual(a, b);
}

const maxUploadBytes = 20 * 1024 * 1024; // 20 MB per uploaded file
const maxAggregateUploadBytes = 50 * 1024 * 1024; // 50 MB total multipart body

function isBodyTooLarge(context: Context): boolean {
  const length = Number(context.req.header('Content-Length'));
  return Number.isFinite(length) && length > maxAggregateUploadBytes;
}

function errorPayload(
  category: ApiError['category'],
  code: string,
  message: string,
  retryable = false,
): { error: ApiError } {
  return { error: { category, code, message, retryable } };
}

function bearerToken(authorization: string | undefined): string | null {
  const match = authorization?.match(/^Bearer ([A-Za-z0-9_-]+)$/);
  return match?.[1] ?? null;
}

function pipelineError(error: unknown): {
  status: 402 | 429;
  payload: { error: ApiError };
} | null {
  if (error instanceof InsufficientCreditsError) {
    return {
      status: 402,
      payload: errorPayload('capacity', 'insufficient-credits', error.message),
    };
  }
  if (error instanceof ActiveJobLimitError) {
    return {
      status: 429,
      payload: errorPayload('capacity', 'too-many-active-jobs', error.message, true),
    };
  }
  return null;
}

async function readFormFile(form: FormData, field: string): Promise<Uint8Array | null> {
  const value = form.get(field);
  if (!(value instanceof File)) return null;
  if (value.size === 0 || value.size > maxUploadBytes) return null;
  return new Uint8Array(await value.arrayBuffer());
}

function parseJsonField(form: FormData, field: string): unknown {
  const value = form.get(field);
  if (typeof value !== 'string') return null;
  try {
    return JSON.parse(value);
  } catch {
    return null;
  }
}

export function createApp(dependencies: AppDependencies | ReadinessCheck): Hono {
  const resolved: AppDependencies =
    typeof dependencies === 'function' ? { checkReadiness: dependencies } : dependencies;
  const app = new Hono();

  app.get('/', (context) =>
    context.json({ service: 'form-api', status: 'ready', contractVersion }),
  );

  app.get('/v1/meta', (context) => {
    context.header('Cache-Control', 'no-store');
    return context.json({ service: 'form-api', contractVersion });
  });

  app.get('/health/live', (context) => context.json({ service: 'form-api', status: 'alive' }));

  app.get('/health/ready', async (context) => {
    const health = await resolved.checkReadiness();
    return context.json(health, health.status === 'ready' ? 200 : 503);
  });

  if (!resolved.database || !resolved.sessionSecret) return app;
  const database = resolved.database;
  const secret = resolved.sessionSecret;
  const lifetimeSeconds = resolved.sessionLifetimeSeconds ?? 60 * 60 * 24 * 30;
  const pipeline =
    resolved.pipeline ??
    (resolved.provider
      ? new PipelineManager(
          database,
          resolved.provider,
          resolved.outfitRanker,
          resolved.pipelineConfig,
        )
      : null);

  app.use('/v1/*', async (context, next) => {
    context.header('Cache-Control', 'no-store');
    await next();
  });

  // Sign-in attempts per client address and minute. In production nginx resolves
  // the address from trusted proxy hops and sends it as X-Real-IP. The first
  // X-Forwarded-For entry is client-controlled, so it is never used here.
  const authLimiter = new RateLimiter(10, 60_000);
  app.use('/v1/auth/*', async (context, next) => {
    if (context.req.method !== 'POST' || context.req.path === '/v1/auth/sign-out') return next();
    const client = context.req.header('X-Real-IP')?.trim() || 'direct';
    if (!authLimiter.take(client))
      return context.json(
        errorPayload(
          'capacity',
          'rate-limited',
          'Too many sign-in attempts. Try again in a minute.',
          true,
        ),
        429,
      );
    return next();
  });

  function issueSession(
    context: Context,
    account: AuthenticatedAccount,
    created: Awaited<ReturnType<typeof createSession>>,
  ) {
    return context.json({
      session: {
        accountId: account.id,
        email: account.email,
        expiresAt: created.session.expiresAt.toISOString(),
        nativeToken: created.token,
      },
    });
  }

  async function currentSession(context: Context): Promise<{
    session: SessionRecord;
    token: string;
  } | null> {
    const token = bearerToken(context.req.header('Authorization'));
    if (!token) return null;
    const session = await authenticateSession(database, token, secret);
    return session ? { session, token } : null;
  }

  // -------------------------------------------------------------------------
  // Auth & Account
  // -------------------------------------------------------------------------

  app.post('/v1/auth/sign-in', async (context) => {
    const parsed = signInRequestSchema.safeParse(await context.req.json().catch(() => null));
    if (!parsed.success) {
      return context.json(
        errorPayload('validation', 'invalid-sign-in-request', 'Enter a valid email and password.'),
        400,
      );
    }
    const account = await verifyCredentials(database, parsed.data);
    if (!account) {
      return context.json(
        errorPayload(
          'authentication',
          'invalid-credentials',
          'The email or password is incorrect.',
        ),
        401,
      );
    }
    const created = await createSession(database, account, secret, lifetimeSeconds);
    return issueSession(context, account, created);
  });

  for (const provider of ['apple', 'google'] as const) {
    app.post(`/v1/auth/${provider}`, async (context) => {
      const parsed = identitySignInRequestSchema.safeParse(
        await context.req.json().catch(() => null),
      );
      if (!parsed.success)
        return context.json(
          errorPayload('validation', 'invalid-sign-in-request', 'Sign-in token missing.'),
          400,
        );
      const identity = await resolved.identityVerifier?.(provider, parsed.data.idToken);
      const account = identity ? await signInWithIdentity(database, identity) : null;
      if (!account)
        return context.json(
          errorPayload('authentication', 'invalid-identity-token', 'Sign-in was not accepted.'),
          401,
        );
      const created = await createSession(database, account, secret, lifetimeSeconds);
      return issueSession(context, account, created);
    });
  }

  const passkeys = resolved.passkeys;
  if (passkeys) {
    // Every new account gets signup credits, and a scripted authenticator can
    // register as often as it likes, so account creation has its own budget
    // on top of the sign-in limit.
    const registrationLimiter = new RateLimiter(5, 60 * 60_000);

    const parseBody = async <Schema extends z.ZodType>(context: Context, schema: Schema) => {
      const parsed = schema.safeParse(await context.req.json().catch(() => null));
      return parsed.success ? (parsed.data as z.infer<Schema>) : null;
    };
    const invalidPasskeyRequest = (context: Context) =>
      context.json(
        errorPayload('validation', 'invalid-sign-in-request', 'Passkey response missing.'),
        400,
      );
    const rejectedPasskey = (context: Context) =>
      context.json(
        errorPayload('authentication', 'invalid-passkey', 'The passkey was not accepted.'),
        401,
      );

    app.post('/v1/auth/passkey/register/options', async (context) =>
      context.json(await startPasskeyRegistration(database, passkeys)),
    );

    app.post('/v1/auth/passkey/register', async (context) => {
      const request = await parseBody(context, passkeyRegistrationRequestSchema);
      if (!request) return invalidPasskeyRequest(context);
      const client = context.req.header('X-Real-IP')?.trim() || 'direct';
      if (!registrationLimiter.take(client))
        return context.json(
          errorPayload(
            'capacity',
            'rate-limited',
            'Too many new accounts from this network. Try again later.',
            true,
          ),
          429,
        );
      const account = await finishPasskeyRegistration(database, passkeys, {
        challengeId: request.challengeId,
        // Transports are free strings on the wire; the library only stores them.
        response: request.response as RegistrationResponseJSON,
      });
      if (!account) return rejectedPasskey(context);
      const created = await createSession(database, account, secret, lifetimeSeconds);
      return issueSession(context, account, created);
    });

    app.post('/v1/auth/passkey/sign-in/options', async (context) =>
      context.json(await startPasskeySignIn(database, passkeys)),
    );

    app.post('/v1/auth/passkey/sign-in', async (context) => {
      const request = await parseBody(context, passkeySignInRequestSchema);
      if (!request) return invalidPasskeyRequest(context);
      const account = await finishPasskeySignIn(database, passkeys, request);
      if (!account) return rejectedPasskey(context);
      const created = await createSession(database, account, secret, lifetimeSeconds);
      return issueSession(context, account, created);
    });
  }

  if (resolved.devSignIn) {
    app.post('/v1/auth/dev', async (context) => {
      const parsed = devSignInRequestSchema.safeParse(await context.req.json().catch(() => null));
      if (!parsed.success)
        return context.json(
          errorPayload('validation', 'invalid-sign-in-request', 'Enter a valid email.'),
          400,
        );
      const email = parsed.data.email.trim().toLowerCase();
      const account = await signInWithIdentity(database, {
        provider: 'dev',
        subject: email,
        email,
      });
      if (!account)
        return context.json(
          errorPayload('authentication', 'account-disabled', 'This account is disabled.'),
          401,
        );
      const created = await createSession(database, account, secret, lifetimeSeconds);
      return issueSession(context, account, created);
    });
  }

  app.get('/v1/auth/session', async (context) => {
    const authenticated = await currentSession(context);
    if (!authenticated) {
      return context.json(
        errorPayload('authentication', 'authentication-required', 'Sign in to continue.'),
        401,
      );
    }
    return context.json({
      session: {
        accountId: authenticated.session.id,
        email: authenticated.session.email,
        expiresAt: authenticated.session.expiresAt.toISOString(),
        nativeToken: null,
      },
    });
  });

  app.post('/v1/auth/sign-out', async (context) => {
    const authenticated = await currentSession(context);
    if (authenticated) await revokeSession(database, authenticated.token, secret);
    return context.body(null, 204);
  });

  app.delete('/v1/account', async (context) => {
    const authenticated = await currentSession(context);
    if (!authenticated)
      return context.json(
        errorPayload('authentication', 'authentication-required', 'Session required.'),
        401,
      );
    await deleteAccount(database, authenticated.session.id);
    return context.body(null, 204);
  });

  // -------------------------------------------------------------------------
  // Credits & Costs
  // -------------------------------------------------------------------------

  app.get('/v1/credits', async (context) => {
    const authenticated = await currentSession(context);
    if (!authenticated)
      return context.json(
        errorPayload('authentication', 'authentication-required', 'Session required.'),
        401,
      );
    return context.json(await creditSummary(database, authenticated.session.id));
  });

  app.get('/v1/generation-costs', async (context) => {
    const authenticated = await currentSession(context);
    if (!authenticated)
      return context.json(
        errorPayload('authentication', 'authentication-required', 'Session required.'),
        401,
      );
    const week = context.req.query('week');
    return context.json({
      costs: await generationCosts(database, authenticated.session.id, week),
    });
  });

  // -------------------------------------------------------------------------
  // Store purchases
  // -------------------------------------------------------------------------

  // RevenueCat webhook. Answers 200 for every event it understands, booked or
  // not, so RevenueCat only retries on real failures.
  app.post('/v1/billing/revenuecat', async (context) => {
    const revenueCat = resolved.revenueCat;
    if (!revenueCat?.webhookAuth)
      return context.json(errorPayload('not-found', 'not-found', 'Not found.'), 404);
    if (!sameSecret(context.req.header('Authorization'), revenueCat.webhookAuth))
      return context.json(
        errorPayload('authentication', 'authentication-required', 'Invalid webhook credentials.'),
        401,
      );
    const parsed = revenueCatWebhookSchema.safeParse(await context.req.json().catch(() => null));
    if (!parsed.success)
      return context.json(
        errorPayload('validation', 'invalid-webhook', 'Invalid RevenueCat event.'),
        400,
      );
    const outcome = await bookStoreEvent(database, parsed.data.event, {
      grantSandbox: revenueCat.grantSandbox,
    });
    console.log(
      `RevenueCat ${parsed.data.event.type} ${parsed.data.event.id}: ${
        outcome.booked ? `booked ${outcome.credits} credits` : outcome.reason
      }`,
    );
    return context.json(outcome);
  });

  // -------------------------------------------------------------------------
  // Stateless AI Pipeline
  // -------------------------------------------------------------------------

  app.post('/v1/pipeline/detect', async (context) => {
    const authenticated = await currentSession(context);
    if (!authenticated)
      return context.json(
        errorPayload('authentication', 'authentication-required', 'Session required.'),
        401,
      );
    if (!pipeline)
      return context.json(
        errorPayload('internal', 'pipeline-unavailable', 'AI pipeline is not configured.'),
        503,
      );
    if (isBodyTooLarge(context))
      return context.json(
        errorPayload('validation', 'payload-too-large', 'Upload exceeds maximum size.'),
        413,
      );
    const form = await context.req.formData().catch(() => null);
    if (!form)
      return context.json(
        errorPayload('validation', 'invalid-multipart', 'Expected multipart/form-data.'),
        400,
      );
    const photo = await readFormFile(form, 'photo');
    if (!photo)
      return context.json(
        errorPayload('validation', 'missing-photo', 'Upload a valid photo file.'),
        400,
      );
    try {
      const jobId = await pipeline.submitDetect(authenticated.session.id, photo);
      return context.json({ jobId }, 202);
    } catch (error) {
      const mapped = pipelineError(error);
      if (mapped) return context.json(mapped.payload, mapped.status);
      throw error;
    }
  });

  app.post('/v1/pipeline/shelf-image', async (context) => {
    const authenticated = await currentSession(context);
    if (!authenticated)
      return context.json(
        errorPayload('authentication', 'authentication-required', 'Session required.'),
        401,
      );
    if (!pipeline)
      return context.json(
        errorPayload('internal', 'pipeline-unavailable', 'AI pipeline is not configured.'),
        503,
      );
    if (isBodyTooLarge(context))
      return context.json(
        errorPayload('validation', 'payload-too-large', 'Upload exceeds maximum size.'),
        413,
      );
    const form = await context.req.formData().catch(() => null);
    if (!form)
      return context.json(
        errorPayload('validation', 'invalid-multipart', 'Expected multipart/form-data.'),
        400,
      );
    const photo = await readFormFile(form, 'photo');
    if (!photo)
      return context.json(
        errorPayload('validation', 'missing-photo', 'Upload a valid photo file.'),
        400,
      );
    const previousShelfImage = await readFormFile(form, 'previousShelfImage');
    const parsed = pipelineShelfImagePayloadSchema.safeParse(parseJsonField(form, 'payload'));
    if (!parsed.success)
      return context.json(
        errorPayload('validation', 'invalid-payload', 'Invalid shelf image payload.'),
        400,
      );
    try {
      const jobId = await pipeline.submitShelfImage(authenticated.session.id, {
        photoBytes: photo,
        previousShelfImageBytes: previousShelfImage ?? undefined,
        payload: (await canChooseQuality(database, authenticated.session.id))
          ? parsed.data
          : { ...parsed.data, quality: 'low' },
      });
      return context.json({ jobId }, 202);
    } catch (error) {
      const mapped = pipelineError(error);
      if (mapped) return context.json(mapped.payload, mapped.status);
      throw error;
    }
  });

  app.post('/v1/pipeline/classify-traits', async (context) => {
    const authenticated = await currentSession(context);
    if (!authenticated)
      return context.json(
        errorPayload('authentication', 'authentication-required', 'Session required.'),
        401,
      );
    if (!pipeline)
      return context.json(
        errorPayload('internal', 'pipeline-unavailable', 'AI pipeline is not configured.'),
        503,
      );
    if (isBodyTooLarge(context))
      return context.json(
        errorPayload('validation', 'payload-too-large', 'Upload exceeds maximum size.'),
        413,
      );
    const form = await context.req.formData().catch(() => null);
    if (!form)
      return context.json(
        errorPayload('validation', 'invalid-multipart', 'Expected multipart/form-data.'),
        400,
      );
    const parsed = pipelineClassifyTraitsPayloadSchema.safeParse(parseJsonField(form, 'payload'));
    if (!parsed.success)
      return context.json(
        errorPayload('validation', 'invalid-payload', 'Invalid classify-traits payload.'),
        400,
      );
    const images: Uint8Array[] = [];
    for (let i = 0; i < parsed.data.items.length; i += 1) {
      const bytes = await readFormFile(form, `image_${i}`);
      if (!bytes)
        return context.json(
          errorPayload('validation', 'missing-image', `Missing image_${i} file.`),
          400,
        );
      images.push(bytes);
    }
    try {
      const jobId = await pipeline.submitClassifyTraits(authenticated.session.id, {
        payload: parsed.data,
        images,
      });
      return context.json({ jobId }, 202);
    } catch (error) {
      const mapped = pipelineError(error);
      if (mapped) return context.json(mapped.payload, mapped.status);
      throw error;
    }
  });

  app.post('/v1/pipeline/propose-looks', async (context) => {
    const authenticated = await currentSession(context);
    if (!authenticated)
      return context.json(
        errorPayload('authentication', 'authentication-required', 'Session required.'),
        401,
      );
    if (!pipeline)
      return context.json(
        errorPayload('internal', 'pipeline-unavailable', 'AI pipeline is not configured.'),
        503,
      );
    const parsed = pipelineProposeLooksRequestSchema.safeParse(
      await context.req.json().catch(() => null),
    );
    if (!parsed.success)
      return context.json(
        errorPayload('validation', 'invalid-payload', 'Invalid propose-looks request.'),
        400,
      );
    try {
      const jobId = await pipeline.submitProposeLooks(authenticated.session.id, parsed.data);
      return context.json({ jobId }, 202);
    } catch (error) {
      const mapped = pipelineError(error);
      if (mapped) return context.json(mapped.payload, mapped.status);
      throw error;
    }
  });

  app.post('/v1/pipeline/generate-look', async (context) => {
    const authenticated = await currentSession(context);
    if (!authenticated)
      return context.json(
        errorPayload('authentication', 'authentication-required', 'Session required.'),
        401,
      );
    if (!pipeline)
      return context.json(
        errorPayload('internal', 'pipeline-unavailable', 'AI pipeline is not configured.'),
        503,
      );
    if (isBodyTooLarge(context))
      return context.json(
        errorPayload('validation', 'payload-too-large', 'Upload exceeds maximum size.'),
        413,
      );
    const form = await context.req.formData().catch(() => null);
    if (!form)
      return context.json(
        errorPayload('validation', 'invalid-multipart', 'Expected multipart/form-data.'),
        400,
      );
    const parsed = pipelineGenerateLookPayloadSchema.safeParse(parseJsonField(form, 'payload'));
    if (!parsed.success)
      return context.json(
        errorPayload('validation', 'invalid-payload', 'Invalid generate-look payload.'),
        400,
      );

    const characterSheetBytes = await readFormFile(form, 'characterSheet');
    const basePhotoBytes = await readFormFile(form, 'basePhoto');
    const referenceImageBytes = await readFormFile(form, 'referenceImage');

    if (parsed.data.mode === 'inspiration' && !characterSheetBytes)
      return context.json(
        errorPayload('validation', 'missing-character-sheet', 'Inspiration mode requires characterSheet.'),
        400,
      );
    if (parsed.data.mode === 'try-on' && !basePhotoBytes)
      return context.json(
        errorPayload('validation', 'missing-base-photo', 'Try-on mode requires basePhoto.'),
        400,
      );

    const garmentImages: Array<{ shelf: Uint8Array; original: Uint8Array }> = [];
    for (let i = 0; i < parsed.data.garments.length; i += 1) {
      const shelf = await readFormFile(form, `garment_shelf_${i}`);
      const original = await readFormFile(form, `garment_orig_${i}`);
      if (!shelf || !original)
        return context.json(
          errorPayload(
            'validation',
            'missing-garment-image',
            `Missing garment_shelf_${i} or garment_orig_${i}.`,
          ),
          400,
        );
      garmentImages.push({ shelf, original });
    }

    try {
      const jobId = await pipeline.submitGenerateLook(authenticated.session.id, {
        payload: (await canChooseQuality(database, authenticated.session.id))
          ? parsed.data
          : { ...parsed.data, quality: 'low', size: '768x960' },
        characterSheetBytes: characterSheetBytes ?? undefined,
        basePhotoBytes: basePhotoBytes ?? undefined,
        referenceImageBytes: referenceImageBytes ?? undefined,
        garmentImages,
      });
      return context.json({ jobId }, 202);
    } catch (error) {
      const mapped = pipelineError(error);
      if (mapped) return context.json(mapped.payload, mapped.status);
      throw error;
    }
  });

  app.get('/v1/pipeline/jobs/:jobId', async (context) => {
    const authenticated = await currentSession(context);
    if (!authenticated)
      return context.json(
        errorPayload('authentication', 'authentication-required', 'Session required.'),
        401,
      );
    if (!pipeline)
      return context.json(
        errorPayload('internal', 'pipeline-unavailable', 'AI pipeline is not configured.'),
        503,
      );
    const job = pipeline.getJob(authenticated.session.id, context.req.param('jobId'));
    if (!job)
      return context.json(
        errorPayload('not-found', 'job-not-found', 'Pipeline job not found or expired.'),
        404,
      );
    return context.json(job);
  });

  app.delete('/v1/pipeline/jobs/:jobId', async (context) => {
    const authenticated = await currentSession(context);
    if (!authenticated)
      return context.json(
        errorPayload('authentication', 'authentication-required', 'Session required.'),
        401,
      );
    if (!pipeline)
      return context.json(
        errorPayload('internal', 'pipeline-unavailable', 'AI pipeline is not configured.'),
        503,
      );
    pipeline.ackJob(authenticated.session.id, context.req.param('jobId'));
    return context.body(null, 204);
  });

  return app;
}
