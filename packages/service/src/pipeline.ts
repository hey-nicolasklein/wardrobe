import { randomUUID } from 'node:crypto';

import type {
  ApiError,
  LookConcept,
  NormalizedBoundingBox,
  PipelineClassifyTraitsPayload,
  PipelineClassifyTraitsResult,
  PipelineDetectResult,
  PipelineGenerateLookPayload,
  PipelineGenerateLookResult,
  PipelineJobKind,
  PipelineJobStatusResponse,
  PipelineProposeLooksRequest,
  PipelineProposeLooksResult,
  PipelineShelfImagePayload,
  PipelineShelfImageResult,
} from '@form/contracts';
import sharp from 'sharp';

import {
  CatalogImageError,
  cropGenerationReference,
  normalizeSourceForProvider,
  removeValidatedChromaBackground,
} from './catalog-images.js';
import {
  CatalogProviderError,
  shelfImageModel,
  shelfImagePromptVersion,
  type CatalogProvider,
  type ItemTraits,
} from './catalog-provider.js';
import {
  calculateCostMicrounits,
  calculateDetectionCostMicrounits,
  defaultCatalogPricing,
  recordCostEvent,
  type CatalogPricing,
} from './costs.js';
import { chargePipelineJob, refundPipelineJob } from './credits.js';
import type { Database } from './database.js';
import {
  createGarmentReferenceBoard,
  createGarmentReferenceCollage,
} from './garment-reference-collage.js';
import { prepareIdentityReference } from './identity-collage.js';
import {
  composeStatelessProposals,
  compressFeedWebp,
  compressShelfPreviewWebp,
  lookFocus,
  lookModel,
  lookPlannerModel,
  lookPrompt,
  pickCamera,
  recentForLookPlan,
  tryOnPrompt,
  upgradeLookPrompt,
} from './look-prompts.js';
import { pickShot, shotPrompt, type ShotWeight } from './look-shots.js';
import type { OutfitRanker } from './outfit-ranker.js';

export type PipelineConfig = {
  detectionModel?: string;
  pricing?: CatalogPricing;
  requestTimeoutMs?: number;
  completedTtlMs?: number;
  sweepIntervalMs?: number;
};

type JobEntry = {
  jobId: string;
  accountId: string;
  kind: PipelineJobKind;
  status: 'queued' | 'running' | 'completed' | 'failed';
  result?: unknown;
  error?: ApiError;
  charged: boolean;
  finishedAtMs?: number;
  fetchedAtMs?: number;
  controller?: AbortController;
};

// The garment's own photo, cropped to the garment the same way as for its
// shelf image. A whole photo of a person shrinks the garment to a few pixels in
// the reference board, and the model then loses its length and volume.
async function garmentOriginal(
  original: Uint8Array,
  box: NormalizedBoundingBox | null | undefined,
): Promise<Uint8Array> {
  if (!box) return original;
  try {
    return await cropGenerationReference(await normalizeSourceForProvider(original), box);
  } catch {
    return original;
  }
}

function mapPipelineError(error: unknown): ApiError {
  if (error instanceof CatalogProviderError) {
    if (error.category === 'moderation') {
      return {
        category: 'moderation',
        code: 'moderation',
        message: 'This image could not be generated due to safety guidelines.',
        retryable: false,
      };
    }
    if (error.category === 'rate-limit' || error.category === 'quota') {
      return {
        category: 'capacity',
        code: error.category,
        message: 'The generation service is busy. Please try again shortly.',
        retryable: true,
      };
    }
    if (error.category === 'validation') {
      return {
        category: 'validation',
        code: 'provider-validation',
        message: 'The generation request could not be processed.',
        retryable: error.retryable,
      };
    }
    return {
      category: 'transient-provider',
      code: error.category,
      message: 'The generation service is temporarily unavailable.',
      retryable: error.retryable,
    };
  }
  if (error instanceof CatalogImageError) {
    return {
      category: error.category === 'chroma-validation' ? 'transient-provider' : 'validation',
      code: error.category,
      message:
        error.category === 'chroma-validation'
          ? 'The generated cutout background was not uniform. Please retry.'
          : 'The image could not be processed.',
      retryable: error.category === 'chroma-validation',
    };
  }
  return {
    category: 'internal',
    code: 'pipeline-failed',
    message: 'Generation failed. Please try again.',
    retryable: true,
  };
}

export class PipelineManager {
  private readonly jobs = new Map<string, JobEntry>();
  private readonly reservedSlots = new Map<string, number>();
  private readonly detectionModel: string;
  private readonly pricing: CatalogPricing;
  private readonly requestTimeoutMs: number;
  private readonly completedTtlMs: number;
  private readonly fetchedGraceMs = 60_000;
  private readonly sweepTimer: ReturnType<typeof setInterval> | null;

  constructor(
    private readonly database: Database,
    private readonly provider: CatalogProvider,
    private readonly outfitRanker?: OutfitRanker,
    config: PipelineConfig = {},
  ) {
    this.detectionModel = config.detectionModel ?? 'gpt-5.6-luna';
    this.pricing = config.pricing ?? defaultCatalogPricing;
    this.requestTimeoutMs = config.requestTimeoutMs ?? 180_000;
    this.completedTtlMs = config.completedTtlMs ?? 5 * 60 * 1_000;
    const sweepIntervalMs = config.sweepIntervalMs ?? 30_000;
    if (sweepIntervalMs > 0) {
      this.sweepTimer = setInterval(() => this.sweepExpired(), sweepIntervalMs);
      this.sweepTimer.unref();
    } else {
      this.sweepTimer = null;
    }
  }

  dispose(): void {
    if (this.sweepTimer) clearInterval(this.sweepTimer);
    for (const entry of this.jobs.values()) {
      entry.controller?.abort();
    }
    this.jobs.clear();
    this.reservedSlots.clear();
  }

  /**
   * Aborts any active jobs and refunds unsettled paid charges before closing
   * the database pool during graceful shutdown.
   */
  async shutdown(): Promise<void> {
    if (this.sweepTimer) clearInterval(this.sweepTimer);
    const refunds: Promise<void>[] = [];
    for (const entry of this.jobs.values()) {
      entry.controller?.abort();
      if (entry.charged && (entry.status === 'queued' || entry.status === 'running')) {
        refunds.push(
          refundPipelineJob(this.database, entry.jobId).catch((err) => {
            console.error(`Shutdown refund failed for job ${entry.jobId}:`, err);
          }),
        );
      }
    }
    await Promise.allSettled(refunds);
    this.jobs.clear();
    this.reservedSlots.clear();
  }

  sweepExpired(nowMs: number = Date.now()): number {
    let evicted = 0;
    for (const [jobId, entry] of this.jobs.entries()) {
      if (entry.status === 'completed' || entry.status === 'failed') {
        const expiredByTtl =
          entry.finishedAtMs !== undefined && nowMs - entry.finishedAtMs >= this.completedTtlMs;
        const expiredByFetch =
          entry.fetchedAtMs !== undefined && nowMs - entry.fetchedAtMs >= this.fetchedGraceMs;
        if (expiredByTtl || expiredByFetch) {
          this.jobs.delete(jobId);
          evicted += 1;
        }
      }
    }
    return evicted;
  }

  activeJobCount(accountId: string): number {
    let count = this.reservedSlots.get(accountId) ?? 0;
    for (const entry of this.jobs.values()) {
      if (
        entry.accountId === accountId &&
        (entry.status === 'queued' || entry.status === 'running')
      ) {
        count += 1;
      }
    }
    return count;
  }

  /**
   * Returns job status scoped to [accountId]. Completed and failed jobs remain
   * briefly replayable (60s grace window) so a dropped HTTP response does not
   * lose a paid result; clients may also call [ackJob] to evict immediately.
   */
  getJob(accountId: string, jobId: string): PipelineJobStatusResponse | null {
    this.sweepExpired();
    const entry = this.jobs.get(jobId);
    if (!entry || entry.accountId !== accountId) return null;

    if (entry.status === 'completed') {
      entry.fetchedAtMs ??= Date.now();
      return {
        jobId: entry.jobId,
        kind: entry.kind,
        status: 'completed',
        result: entry.result,
      };
    }
    if (entry.status === 'failed') {
      entry.fetchedAtMs ??= Date.now();
      return {
        jobId: entry.jobId,
        kind: entry.kind,
        status: 'failed',
        error: entry.error!,
      };
    }
    return {
      jobId: entry.jobId,
      kind: entry.kind,
      status: entry.status,
    };
  }

  /** Explicitly evicts a completed or failed job from RAM once the client persisted it. */
  ackJob(accountId: string, jobId: string): boolean {
    const entry = this.jobs.get(jobId);
    if (!entry || entry.accountId !== accountId) return false;
    if (entry.status !== 'completed' && entry.status !== 'failed') return false;
    this.jobs.delete(jobId);
    return true;
  }

  private async enqueue<T>(
    accountId: string,
    kind: PipelineJobKind,
    work: (signal: AbortSignal) => Promise<T>,
  ): Promise<string> {
    // Reserve a slot synchronously BEFORE awaiting Postgres so simultaneous
    // submissions cannot bypass maxActiveJobsPerAccount.
    const priorActive = this.activeJobCount(accountId);
    this.reservedSlots.set(accountId, (this.reservedSlots.get(accountId) ?? 0) + 1);

    const jobId = randomUUID();
    let charged = false;
    try {
      charged = await chargePipelineJob(this.database, {
        accountId,
        jobId,
        kind,
        activeJobCount: priorActive,
      });
    } finally {
      const remaining = (this.reservedSlots.get(accountId) ?? 1) - 1;
      if (remaining <= 0) this.reservedSlots.delete(accountId);
      else this.reservedSlots.set(accountId, remaining);
    }

    const entry: JobEntry = {
      jobId,
      accountId,
      kind,
      status: 'queued',
      charged,
    };
    this.jobs.set(jobId, entry);

    queueMicrotask(() => {
      void this.run(entry, work);
    });

    return jobId;
  }

  private async run<T>(entry: JobEntry, work: (signal: AbortSignal) => Promise<T>): Promise<void> {
    entry.status = 'running';
    const startedAtMs = Date.now();
    const controller = new AbortController();
    entry.controller = controller;
    const timer = setTimeout(() => controller.abort(), this.requestTimeoutMs);
    try {
      const result = await work(controller.signal);
      entry.status = 'completed';
      entry.result = result;
      entry.finishedAtMs = Date.now();
    } catch (error) {
      entry.status = 'failed';
      entry.error = mapPipelineError(error);
      entry.finishedAtMs = Date.now();
      // Clients only see the mapped error, so the cause lives in the server log.
      console.error(
        `Pipeline job ${entry.jobId} (${entry.kind}) failed after ${entry.finishedAtMs - startedAtMs}ms: ${entry.error.category}/${entry.error.code}`,
        error,
      );
      if (entry.charged) {
        await refundPipelineJob(this.database, entry.jobId).catch((refundError) => {
          console.error(`Failed to refund credits for job ${entry.jobId}:`, refundError);
        });
      }
    } finally {
      entry.controller = undefined;
      clearTimeout(timer);
    }
  }

  async submitDetect(accountId: string, photoBytes: Uint8Array): Promise<string> {
    return this.enqueue<PipelineDetectResult>(accountId, 'detect', async (signal) => {
      const normalized = await normalizeSourceForProvider(photoBytes);
      const detected = await this.provider.detect({
        jpegBytes: normalized,
        model: this.detectionModel,
        signal,
      });
      const costMicrounits = calculateDetectionCostMicrounits(detected.usage, this.pricing);
      await recordCostEvent(this.database, {
        accountId,
        kind: 'detection',
        costMicrounits,
      }).catch(() => {});
      return {
        detections: detected.detections,
        subjectBox: detected.subject ?? null,
        model: this.detectionModel,
        providerRequestId: detected.requestId,
        costMicrounits,
      };
    });
  }

  async submitShelfImage(
    accountId: string,
    input: {
      photoBytes: Uint8Array;
      previousShelfImageBytes?: Uint8Array;
      payload: PipelineShelfImagePayload;
    },
  ): Promise<string> {
    return this.enqueue<PipelineShelfImageResult>(accountId, 'shelf-image', async (signal) => {
      const normalized = await normalizeSourceForProvider(input.photoBytes);
      const referenceJpeg = input.payload.boundingBox
        ? await cropGenerationReference(normalized, input.payload.boundingBox)
        : normalized;

      const generated = await this.provider.generate({
        referenceJpeg,
        previousShelfImage: input.previousShelfImageBytes,
        feedback: input.payload.feedback,
        metadata: input.payload.metadata,
        model: shelfImageModel,
        quality: input.payload.quality,
        size: input.payload.size,
        promptVersion: shelfImagePromptVersion,
        signal,
      });

      const { transparentPng } = await removeValidatedChromaBackground(generated.pngBytes);
      const previewWebp = await compressShelfPreviewWebp(transparentPng);

      // Best-effort traits classification right after generating the shelf image.
      let traits: ItemTraits | null = null;
      try {
        const classified = await this.provider.classifyTraits({
          items: [{ id: 'item', metadata: input.payload.metadata, png: transparentPng }],
          model: lookPlannerModel,
          signal,
        });
        traits = classified.get('item') ?? null;
      } catch {
        traits = null;
      }

      const costMicrounits = calculateCostMicrounits(generated.usage, this.pricing);
      await recordCostEvent(this.database, {
        accountId,
        kind: 'wardrobe',
        costMicrounits,
      }).catch(() => {});

      return {
        transparentPngBase64: transparentPng.toString('base64'),
        previewWebpBase64: previewWebp.toString('base64'),
        traits,
        model: shelfImageModel,
        quality: input.payload.quality,
        size: input.payload.size,
        promptVersion: shelfImagePromptVersion,
        providerRequestId: generated.requestId,
        costMicrounits,
      };
    });
  }

  async submitClassifyTraits(
    accountId: string,
    input: {
      payload: PipelineClassifyTraitsPayload;
      images: Uint8Array[];
    },
  ): Promise<string> {
    return this.enqueue<PipelineClassifyTraitsResult>(
      accountId,
      'classify-traits',
      async (signal) => {
        const classified = await this.provider.classifyTraits({
          items: input.payload.items.map((item, index) => ({
            id: item.id,
            metadata: item.metadata,
            png: input.images[index]!,
          })),
          model: lookPlannerModel,
          signal,
        });
        return {
          traits: Object.fromEntries(classified.entries()),
        };
      },
    );
  }

  async submitProposeLooks(
    accountId: string,
    request: PipelineProposeLooksRequest,
  ): Promise<string> {
    return this.enqueue<PipelineProposeLooksResult>(
      accountId,
      'propose-looks',
      async (signal) => {
        const proposals = await composeStatelessProposals(request, {
          provider: this.provider,
          outfitRanker: this.outfitRanker,
          signal,
        });
        return { proposals };
      },
    );
  }

  async submitGenerateLook(
    accountId: string,
    input: {
      payload: PipelineGenerateLookPayload;
      characterSheetBytes?: Uint8Array;
      basePhotoBytes?: Uint8Array;
      referenceImageBytes?: Uint8Array;
      garmentImages: Array<{ shelf: Uint8Array; original: Uint8Array }>;
    },
  ): Promise<string> {
    return this.enqueue<PipelineGenerateLookResult>(
      accountId,
      'generate-look',
      async (signal) => {
        const { payload } = input;
        const itemIds = payload.garments.map((g) => g.id);
        let concept: LookConcept | null = payload.concept;

        // Plan concept for inspiration looks that don't already carry one (or reshoots).
        if (payload.mode === 'inspiration' && (!concept || payload.reshoot)) {
          const shotId = pickShot(
            payload.shotWeights as ShotWeight[],
            payload.style,
            payload.excludeShot ?? undefined,
          );
          const planned = await this.provider.planLook({
            candidates: payload.garments.map((g) => ({
              id: g.id,
              metadata: {
                name: g.name,
                category: g.category,
                colors: g.colors,
                notes: null,
              },
              ...(g.warmth ? { warmth: g.warmth } : {}),
              ...(g.kind ? { kind: g.kind } : {}),
              ...(g.formality ? { formality: g.formality } : {}),
            })),
            recent: recentForLookPlan(payload.recentLooks, itemIds),
            exactItemIds: itemIds,
            categories: [],
            occasion: payload.occasion,
            style: payload.style,
            shots: [{ id: shotId, description: shotPrompt(shotId)! }],
            model: lookPlannerModel,
            signal,
          });
          concept = {
            ...planned.concept,
            ...(payload.style === 'mirror' ? {} : { camera: pickCamera(payload.occasion) }),
          };
        }

        // Build garment reference collages + board (identical to prior worker pipeline).
        const garmentCollages = await Promise.all(
          input.garmentImages.map(async ({ shelf, original }, index) =>
            createGarmentReferenceCollage(
              shelf,
              await garmentOriginal(original, payload.garments[index]?.boundingBox),
            ),
          ),
        );
        const board = await createGarmentReferenceBoard(garmentCollages);

        const refs: Uint8Array[] =
          payload.mode === 'try-on'
            ? [input.basePhotoBytes!, board]
            : [await prepareIdentityReference(input.characterSheetBytes!), board];

        if (payload.preserveComposition && input.referenceImageBytes) {
          refs.unshift(input.referenceImageBytes);
        }

        const focus =
          payload.completion === 'selected'
            ? lookFocus(payload.garments.map((g) => g.category))
            : null;
        const prompt =
          payload.mode === 'try-on'
            ? tryOnPrompt(payload.garments)
            : payload.preserveComposition && input.referenceImageBytes
              ? upgradeLookPrompt(payload.garments.length)
              : lookPrompt(
                  concept!,
                  payload.garments,
                  payload.identityNote,
                  payload.completion === 'wardrobe',
                  {
                    style: payload.style,
                    focus,
                    occasion: payload.occasion,
                  },
                );

        const generated = await this.provider.generateComposite({
          references: refs,
          prompt,
          model: lookModel,
          quality: payload.quality,
          size: payload.size,
          ...(payload.mode === 'try-on' ? { moderation: 'low' as const } : {}),
          signal,
        });

        const meta = await sharp(generated.pngBytes, { failOn: 'error' }).metadata();
        const width = meta.width ?? (payload.size === '1024x1280' ? 1024 : 768);
        const height = meta.height ?? (payload.size === '1024x1280' ? 1280 : 960);
        const feedWebp = await compressFeedWebp(generated.pngBytes);

        const costMicrounits = calculateCostMicrounits(generated.usage, this.pricing);
        await recordCostEvent(this.database, {
          accountId,
          kind: 'look',
          costMicrounits,
        }).catch(() => {});

        return {
          pngBase64: generated.pngBytes.toString('base64'),
          feedWebpBase64: feedWebp.toString('base64'),
          width,
          height,
          itemIds,
          concept,
          model: lookModel,
          quality: payload.quality,
          size: payload.size,
          providerRequestId: generated.requestId,
          costMicrounits,
        };
      },
    );
  }
}
