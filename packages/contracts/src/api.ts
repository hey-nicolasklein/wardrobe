import { z } from 'zod';

import {
  garmentDetectionSchema,
  generationCostSummarySchema,
  generationQualitySchema,
  generationSizeSchema,
  itemMetadataSchema,
  itemTraitsSchema,
  lookCompletionSchema,
  lookConceptSchema,
  lookOccasionSchema,
  lookReasonSchema,
  lookSizeSchema,
  lookStyleSchema,
  normalizedBoundingBoxSchema,
  opaqueIdSchema,
  supportedCategorySchema,
} from './domain.js';

export const idempotencyKeySchema = z.string().min(16).max(128);

export const apiErrorCategorySchema = z.enum([
  'validation',
  'offline',
  'authentication',
  'authorization',
  'not-found',
  'conflict',
  'transient-provider',
  'moderation',
  'capacity',
  'internal',
]);

export const apiErrorSchema = z
  .object({
    category: apiErrorCategorySchema,
    code: z
      .string()
      .regex(/^[a-z0-9-]+$/)
      .max(80),
    message: z.string().min(1).max(500),
    retryable: z.boolean(),
    fieldErrors: z.record(z.string(), z.array(z.string())).optional(),
    requestId: z.string().min(1).max(128).optional(),
  })
  .strict();

export const errorResponseSchema = z.object({ error: apiErrorSchema }).strict();

export const accountCredentialsSchema = z
  .object({
    email: z.email(),
    password: z.string().min(1).max(256),
  })
  .strict();

// Sessions are bearer tokens only. Shipped app builds still send `transport: 'token'`.
const transportSchema = z.literal('token').optional();

export const signInRequestSchema = accountCredentialsSchema
  .extend({ transport: transportSchema })
  .strict();

export const identitySignInRequestSchema = z
  .object({
    idToken: z.string().min(1).max(8192),
    transport: transportSchema,
  })
  .strict();

// Only served when the API runs with DEV_SIGN_IN=true.
export const devSignInRequestSchema = z
  .object({
    email: z.email(),
    transport: transportSchema,
  })
  .strict();

const base64UrlSchema = z.string().min(1).max(16_384).regex(/^[A-Za-z0-9_-]+={0,2}$/);

function passkeyCredentialSchema<Shape extends z.ZodRawShape>(response: Shape) {
  return z
    .object({
      id: base64UrlSchema,
      rawId: base64UrlSchema,
      type: z.literal('public-key'),
      response: z.object({ clientDataJSON: base64UrlSchema, ...response }).loose(),
      clientExtensionResults: z.record(z.string(), z.unknown()).default({}),
      authenticatorAttachment: z.enum(['platform', 'cross-platform']).optional(),
    })
    .strict();
}

// Answers a ceremony started by POST /v1/auth/passkey/register/options. The
// service verifies the WebAuthn fields; this only checks their shape.
export const passkeyRegistrationRequestSchema = z
  .object({
    challengeId: z.uuid(),
    response: passkeyCredentialSchema({
      attestationObject: base64UrlSchema,
      transports: z.array(z.string().max(32)).max(8).optional(),
    }),
    transport: transportSchema,
  })
  .strict();

// Answers a ceremony started by POST /v1/auth/passkey/sign-in/options.
export const passkeySignInRequestSchema = z
  .object({
    challengeId: z.uuid(),
    response: passkeyCredentialSchema({
      authenticatorData: base64UrlSchema,
      signature: base64UrlSchema,
      userHandle: base64UrlSchema.optional(),
    }),
    transport: transportSchema,
  })
  .strict();

export const creditsResponseSchema = z
  .object({ metered: z.boolean(), balance: z.number().int() })
  .strict();

export const sessionSchema = z
  .object({
    accountId: opaqueIdSchema,
    // Null for passkey accounts.
    email: z.email().nullable(),
    expiresAt: z.iso.datetime({ offset: true }),
    nativeToken: z.string().min(32).nullable(),
  })
  .strict();

export const signInResponseSchema = z.object({ session: sessionSchema }).strict();
export const currentSessionResponseSchema = z.object({ session: sessionSchema }).strict();

export const generationCostSummaryResponseSchema = z
  .object({ costs: generationCostSummarySchema })
  .strict();

// ---------------------------------------------------------------------------
// Stateless AI Pipeline contracts
// ---------------------------------------------------------------------------

export const pipelineJobKindSchema = z.enum([
  'detect',
  'shelf-image',
  'classify-traits',
  'propose-looks',
  'generate-look',
]);

export const pipelineJobAcceptedResponseSchema = z
  .object({
    jobId: opaqueIdSchema,
  })
  .strict();

// Payload JSON for POST /v1/pipeline/shelf-image (multipart: photo, optional previousShelfImage, payload)
export const pipelineShelfImagePayloadSchema = z
  .object({
    metadata: itemMetadataSchema,
    boundingBox: normalizedBoundingBoxSchema.nullable().default(null),
    quality: generationQualitySchema.default('low'),
    size: generationSizeSchema.default('816x816'),
    feedback: z.string().trim().min(1).max(1_000).nullable().default(null),
  })
  .strict();

// Payload JSON for POST /v1/pipeline/classify-traits (multipart: payload + image_0, image_1, ...)
export const pipelineClassifyTraitsPayloadSchema = z
  .object({
    items: z
      .array(
        z
          .object({
            id: z.string().min(1).max(128),
            metadata: itemMetadataSchema,
          })
          .strict(),
      )
      .min(1)
      .max(20),
  })
  .strict();

export const pipelineCandidateItemSchema = z
  .object({
    id: z.string().min(1).max(128),
    metadata: itemMetadataSchema,
    warmth: z.enum(['light', 'mid', 'warm']).optional(),
    kind: z.string().min(1).max(60).optional(),
    formality: z.enum(['casual', 'smart-casual', 'business', 'formal']).optional(),
    createdAt: z.iso.datetime({ offset: true }).optional(),
  })
  .strict();

export const pipelineShotWeightSchema = z
  .object({
    style: lookStyleSchema,
    shot: z.string().min(1).max(40),
    likes: z.number().int().nonnegative(),
    recent: z.boolean(),
    hidden: z.boolean(),
    weight: z.number().nonnegative(),
    chance: z.number().min(0).max(1),
  })
  .strict();

export const pipelineRecentLookSchema = z
  .object({
    itemIds: z.array(z.string().min(1).max(128)),
    concept: lookConceptSchema.nullable().default(null),
  })
  .strict();

export const pipelineLikedOutfitSchema = z
  .object({
    collection: z.string().min(1).max(40),
    outfit: z.array(
      z
        .object({
          name: z.string().min(1).max(80),
          category: supportedCategorySchema,
          colors: z.array(z.string().min(1).max(32)),
          traits: z
            .object({
              warmth: z.enum(['light', 'mid', 'warm']),
              kind: z.string().min(1).max(60),
              formality: z.enum(['casual', 'smart-casual', 'business', 'formal']),
            })
            .strict()
            .optional(),
        })
        .strict(),
    ),
  })
  .strict();

// JSON body for POST /v1/pipeline/propose-looks
export const pipelineProposeLooksRequestSchema = z
  .object({
    candidates: z.array(pipelineCandidateItemSchema).min(1).max(500),
    exactItemIds: z.array(z.string().min(1).max(128)).max(12).default([]),
    categories: z.array(supportedCategorySchema).max(9).default([]),
    occasion: lookOccasionSchema.nullable().default(null),
    style: lookStyleSchema.default('candid'),
    completion: lookCompletionSchema.default('wardrobe'),
    count: z.number().int().min(1).max(4).default(3),
    excludedItemIds: z.array(z.string().min(1).max(128)).max(200).default([]),
    recentLooks: z.array(pipelineRecentLookSchema).max(30).default([]),
    siblingLooks: z.array(pipelineRecentLookSchema).max(20).default([]),
    likedOutfits: z.array(pipelineLikedOutfitSchema).max(40).default([]),
    shotWeights: z.array(pipelineShotWeightSchema).default([]),
  })
  .strict();

// Payload JSON for POST /v1/pipeline/generate-look (multipart: payload + images)
// Images sent as multipart fields:
// - `characterSheet` (inspiration mode) or `basePhoto` (try-on mode)
// - `referenceImage` (optional, for preserveComposition quality upgrade)
// - `garment_shelf_<index>` and `garment_orig_<index>` for each item in `garments` (in order)
export const pipelineGarmentInputSchema = z
  .object({
    id: z.string().min(1).max(128),
    name: z.string().min(1).max(80),
    category: supportedCategorySchema,
    colors: z.array(z.string().min(1).max(32)).min(1).max(6),
    kind: z.string().min(1).max(60).nullable().optional(),
    warmth: z.enum(['light', 'mid', 'warm']).optional(),
    formality: z.enum(['casual', 'smart-casual', 'business', 'formal']).optional(),
    // Where the garment sits in its `garment_orig_<index>` photo. The server
    // crops the photo to it so the reference shows the garment, not the scene.
    boundingBox: normalizedBoundingBoxSchema.nullable().optional(),
  })
  .strict();

export const pipelineGenerateLookPayloadSchema = z
  .object({
    mode: z.enum(['inspiration', 'try-on']),
    garments: z.array(pipelineGarmentInputSchema).min(1).max(12),
    quality: generationQualitySchema.default('low'),
    size: lookSizeSchema.default('768x960'),
    style: lookStyleSchema.default('candid'),
    completion: lookCompletionSchema.default('wardrobe'),
    occasion: lookOccasionSchema.nullable().default(null),
    identityNote: z.string().trim().max(1_000).nullable().default(null),
    concept: lookConceptSchema.nullable().default(null),
    preserveComposition: z.boolean().default(false),
    reshoot: z.boolean().default(false),
    excludeShot: z.string().min(1).max(40).nullable().default(null),
    shotWeights: z.array(pipelineShotWeightSchema).default([]),
    recentLooks: z.array(pipelineRecentLookSchema).max(20).default([]),
    categories: z.array(supportedCategorySchema).max(9).default([]),
  })
  .strict();

// Completed job result schemas
export const pipelineDetectResultSchema = z
  .object({
    detections: z.array(garmentDetectionSchema),
    subjectBox: normalizedBoundingBoxSchema.nullable(),
    model: z.string().min(1).max(64),
    providerRequestId: z.string().min(1).max(255).nullable(),
    costMicrounits: z.number().int().nonnegative(),
  })
  .strict();

export const pipelineShelfImageResultSchema = z
  .object({
    transparentPngBase64: z.string().min(1),
    previewWebpBase64: z.string().min(1),
    traits: itemTraitsSchema.nullable(),
    model: z.string().min(1).max(64),
    quality: generationQualitySchema,
    size: generationSizeSchema,
    promptVersion: z.string().min(1).max(64),
    providerRequestId: z.string().min(1).max(255).nullable(),
    costMicrounits: z.number().int().nonnegative(),
  })
  .strict();

export const pipelineClassifyTraitsResultSchema = z
  .object({
    traits: z.record(z.string(), itemTraitsSchema),
  })
  .strict();

export const pipelineProposalItemSchema = z
  .object({
    itemIds: z.array(z.string().min(1).max(128)),
    concept: lookConceptSchema.nullable(),
    reasons: z.array(lookReasonSchema),
  })
  .strict();

export const pipelineProposeLooksResultSchema = z
  .object({
    proposals: z.array(pipelineProposalItemSchema),
  })
  .strict();

export const pipelineGenerateLookResultSchema = z
  .object({
    pngBase64: z.string().min(1),
    feedWebpBase64: z.string().min(1),
    width: z.number().int().positive(),
    height: z.number().int().positive(),
    itemIds: z.array(z.string().min(1).max(128)),
    concept: lookConceptSchema.nullable(),
    model: z.string().min(1).max(64),
    quality: generationQualitySchema,
    size: lookSizeSchema,
    providerRequestId: z.string().min(1).max(255).nullable(),
    costMicrounits: z.number().int().nonnegative(),
  })
  .strict();

export const pipelineJobStatusResponseSchema = z.discriminatedUnion('status', [
  z
    .object({
      jobId: opaqueIdSchema,
      kind: pipelineJobKindSchema,
      status: z.enum(['queued', 'running']),
    })
    .strict(),
  z
    .object({
      jobId: opaqueIdSchema,
      kind: pipelineJobKindSchema,
      status: z.literal('completed'),
      result: z.unknown(),
    })
    .strict(),
  z
    .object({
      jobId: opaqueIdSchema,
      kind: pipelineJobKindSchema,
      status: z.literal('failed'),
      error: apiErrorSchema,
    })
    .strict(),
]);

export type ApiErrorCategory = z.infer<typeof apiErrorCategorySchema>;
export type ApiError = z.infer<typeof apiErrorSchema>;
export type SignInRequest = z.infer<typeof signInRequestSchema>;
export type SignInResponse = z.infer<typeof signInResponseSchema>;
export type IdentitySignInRequest = z.infer<typeof identitySignInRequestSchema>;
export type DevSignInRequest = z.infer<typeof devSignInRequestSchema>;
export type PasskeyRegistrationRequest = z.infer<typeof passkeyRegistrationRequestSchema>;
export type PasskeySignInRequest = z.infer<typeof passkeySignInRequestSchema>;
export type CreditsResponse = z.infer<typeof creditsResponseSchema>;
export type PipelineJobKind = z.infer<typeof pipelineJobKindSchema>;
export type PipelineShelfImagePayload = z.infer<typeof pipelineShelfImagePayloadSchema>;
export type PipelineClassifyTraitsPayload = z.infer<typeof pipelineClassifyTraitsPayloadSchema>;
export type PipelineProposeLooksRequest = z.infer<typeof pipelineProposeLooksRequestSchema>;
export type PipelineGenerateLookPayload = z.infer<typeof pipelineGenerateLookPayloadSchema>;
export type PipelineDetectResult = z.infer<typeof pipelineDetectResultSchema>;
export type PipelineShelfImageResult = z.infer<typeof pipelineShelfImageResultSchema>;
export type PipelineClassifyTraitsResult = z.infer<typeof pipelineClassifyTraitsResultSchema>;
export type PipelineProposeLooksResult = z.infer<typeof pipelineProposeLooksResultSchema>;
export type PipelineGenerateLookResult = z.infer<typeof pipelineGenerateLookResultSchema>;
export type PipelineJobStatusResponse = z.infer<typeof pipelineJobStatusResponseSchema>;
