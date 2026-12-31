import { z } from 'zod';

export const opaqueIdSchema = z.string().min(16).max(128);
export const recordVersionSchema = z.number().int().nonnegative();
export const timestampSchema = z.iso.datetime({ offset: true });

export const itemStateSchema = z.enum(['wanting', 'owning', 'archived']);

export const itemStatusSchema = z.enum([
  'detecting',
  'reviewing-metadata',
  'queued',
  'generating',
  'needs-review',
  'ready',
  'failed',
]);

export const supportedCategorySchema = z.enum([
  'top',
  'jacket',
  'coat',
  'pants',
  'skirt',
  'dress',
  'shoes',
  'bag',
  'hat',
  'scarf',
  'accessory',
]);

export const detectionCategorySchema = z.enum([...supportedCategorySchema.options, 'unsupported']);

export const itemNameSchema = z.string().trim().min(1).max(80);
export const colorSchema = z.string().trim().min(1).max(32);

export const itemMetadataSchema = z
  .object({
    name: itemNameSchema,
    category: supportedCategorySchema,
    colors: z.array(colorSchema).min(1).max(6),
    notes: z.string().trim().max(2_000).nullable(),
  })
  .strict();

// Derived filter tags, set by the worker shortly after intake. Null until then.
export const itemTraitsSchema = z
  .object({
    warmth: z.enum(['light', 'mid', 'warm']),
    kind: z.string().min(1).max(60),
    brand: z.string().min(1).max(40).nullable(),
    formality: z.enum(['casual', 'smart-casual', 'business', 'formal']),
  })
  .strict();

export const normalizedBoundingBoxSchema = z
  .object({
    x: z.number().int().min(0).max(999),
    y: z.number().int().min(0).max(999),
    width: z.number().int().min(1).max(1_000),
    height: z.number().int().min(1).max(1_000),
  })
  .strict()
  .refine(({ x, width }) => x + width <= 1_000, {
    message: 'x + width must fit in the normalized 1000-unit frame',
    path: ['width'],
  })
  .refine(({ y, height }) => y + height <= 1_000, {
    message: 'y + height must fit in the normalized 1000-unit frame',
    path: ['height'],
  });

export const garmentDetectionSchema = z
  .object({
    id: opaqueIdSchema,
    name: itemNameSchema,
    category: detectionCategorySchema,
    colors: z.array(colorSchema).min(1).max(6),
    boundingBox: normalizedBoundingBoxSchema,
  })
  .strict();

export const generationQualitySchema = z.enum(['low', 'medium', 'high']);
export const generationSizeSchema = z.literal('816x816');
export const generationStateSchema = z.enum([
  'queued',
  'processing',
  'needs-review',
  'kept',
  'rejected',
  'failed',
]);

export const wardrobeItemSchema = z
  .object({
    id: opaqueIdSchema,
    sourcePhotoId: opaqueIdSchema,
    state: itemStateSchema,
    status: itemStatusSchema,
    metadata: itemMetadataSchema,
    traits: itemTraitsSchema.nullable(),
    currentShelfImageVersionId: opaqueIdSchema.nullable(),
    recordVersion: recordVersionSchema,
    createdAt: timestampSchema,
    updatedAt: timestampSchema,
  })
  .strict();

export const lookConceptSchema = z
  .object({
    activity: z.string().trim().min(1).max(300),
    scene: z.string().trim().min(1).max(300),
    framing: z.enum(['full-body', 'three-quarter']),
    mood: z.string().trim().min(1).max(200),
    // The camera setup the planner picked, an id from the service's shot catalog.
    shot: z.string().min(1).max(40).optional(),
    // The device the photo is taken with, see lookCameras in the service.
    camera: z.enum(['iphone', 'flash']).optional(),
  })
  .strict();
// How a feed image is photographed. `candid` is the original friend-snapshot look.
export const lookStyleSchema = z.enum(['candid', 'street', 'mirror']);
// What fills the outfit around the picked pieces: more wardrobe pieces, garments
// the image model invents, or nothing, with the photo framed on the picked pieces.
export const lookCompletionSchema = z.enum(['wardrobe', 'model', 'selected']);
export const lookSizeSchema = z.enum(['1024x1280', '768x960']);
export const lookOccasionSchema = z.enum(['night-out', 'party', 'business', 'casual']);
// Why a proposal was suggested, as facts the client words itself.
export const lookReasonSchema = z.discriminatedUnion('kind', [
  z.object({ kind: z.enum(['new-piece', 'never-styled', 'rarely-styled']), itemId: opaqueIdSchema }).strict(),
  z.object({ kind: z.literal('your-pick'), itemIds: z.array(opaqueIdSchema).min(1) }).strict(),
  z.object({ kind: z.literal('occasion'), occasion: lookOccasionSchema }).strict(),
  z.object({ kind: z.literal('fresh') }).strict(),
]);

export const generationCostSummarySchema = z
  .object({
    lookTotalMicrounits: z.number().int().nonnegative(),
    successfulLookCount: z.number().int().nonnegative(),
    averageSuccessfulLookMicrounits: z.number().int().nonnegative(),
    characterSheetTotalMicrounits: z.number().int().nonnegative(),
    wardrobeTotalMicrounits: z.number().int().nonnegative(),
    wardrobeRequestCount: z.number().int().nonnegative(),
    detectionTotalMicrounits: z.number().int().nonnegative(),
    detectionRequestCount: z.number().int().nonnegative(),
  })
  .strict();

export type ItemState = z.infer<typeof itemStateSchema>;
export type ItemStatus = z.infer<typeof itemStatusSchema>;
export type SupportedCategory = z.infer<typeof supportedCategorySchema>;
export type ItemMetadata = z.infer<typeof itemMetadataSchema>;
export type NormalizedBoundingBox = z.infer<typeof normalizedBoundingBoxSchema>;
export type GarmentDetection = z.infer<typeof garmentDetectionSchema>;
export type GenerationQuality = z.infer<typeof generationQualitySchema>;
export type WardrobeItem = z.infer<typeof wardrobeItemSchema>;
export type LookConcept = z.infer<typeof lookConceptSchema>;
export type LookReason = z.infer<typeof lookReasonSchema>;
export type LookOccasion = z.infer<typeof lookOccasionSchema>;
export type LookStyle = z.infer<typeof lookStyleSchema>;
