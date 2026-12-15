import { randomUUID } from 'node:crypto';

import type {
  ApiError,
  LookConcept,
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
};

function mapPipelineError(error: unknown): ApiError {
  if (error instanceof CatalogProviderError) {
    if (error.category === 'moderation') {
      return {
        category: 'moderation',
        code: 'moderation-rejected',
        message: error.message,
        retryable: false,
      };
    }
    if (error.category === 'rate-limit' || error.category === 'quota') {
      return {
        category: 'capacity',
        code: error.category,
        message: error.message,
        retryable: error.retryable,
      };
    }
    if (error.category === 'validation') {
      return {
        category: 'validation',
        code: 'provider-validation',
        message: error.message,
        retryable: error.retryable,
      };
    }
    return {
      category: 'transient-provider',
      code: error.category,
      message: error.message,
      retryable: error.retryable,
    };
  }
  if (error instanceof CatalogImageError) {
    return {
      category: error.category === 'chroma-validation' ? 'transient-provider' : 'validation',
      code: error.category,
      message: error.message,
      retryable: error.category === 'chroma-validation',
    };
  }
  return {
    category: 'internal',
    code: 'pipeline-failed',
    message: error instanceof Error ? error.message : 'Pipeline execution failed.',
    retryable: true,
  };
}

export class PipelineManager {
  private readonly jobs = new Map<string, JobEntry>();
  private readonly detectionModel: string;
  private readonly pricing: CatalogPricing;
  private readonly requestTimeoutMs: number;
  private readonly completedTtlMs: number;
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
    this.jobs.clear();
  }

  sweepExpired(nowMs: number = Date.now()): number {
    let evicted = 0;
    for (const [jobId, entry] of this.jobs.entries()) {
      if (
        (entry.status === 'completed' || entry.status === 'failed') &&
        entry.finishedAtMs !== undefined &&
        nowMs - entry.finishedAtMs >= this.completedTtlMs
      ) {
        this.jobs.delete(jobId);
        evicted += 1;
      }
    }
    return evicted;
  }

  activeJobCount(accountId: string): number {
    let count = 0;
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
   * Returns job status scoped to [accountId]. Completed and failed jobs are
   * evicted from RAM immediately after being fetched once.
   */
  getJob(accountId: string, jobId: string): PipelineJobStatusResponse | null {
    this.sweepExpired();
    const entry = this.jobs.get(jobId);
    if (!entry || entry.accountId !== accountId) return null;

    if (entry.status === 'completed') {
      this.jobs.delete(jobId);
      return {
        jobId: entry.jobId,
        kind: entry.kind,
        status: 'completed',
        result: entry.result,
      };
    }
    if (entry.status === 'failed') {
      this.jobs.delete(jobId);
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

  private async enqueue<T>(
    accountId: string,
    kind: PipelineJobKind,
    work: (signal: AbortSignal) => Promise<T>,
  ): Promise<string> {
    const jobId = randomUUID();
    const charged = await chargePipelineJob(this.database, {
      accountId,
      jobId,
      kind,
      activeJobCount: this.activeJobCount(accountId),
    });

    const entry: JobEntry = {
      jobId,
      accountId,
      kind,
      status: 'queued',
      charged,
    };
    this.jobs.set(jobId, entry);

    // Kick off in memory without blocking the 202 response.
    queueMicrotask(() => {
      void this.run(entry, work);
    });

    return jobId;
  }

  private async run<T>(entry: JobEntry, work: (signal: AbortSignal) => Promise<T>): Promise<void> {
    entry.status = 'running';
    const controller = new AbortController();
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
      if (entry.charged) {
        await refundPipelineJob(this.database, entry.jobId).catch((refundError) => {
          console.error(`Failed to refund credits for job ${entry.jobId}:`, refundError);
        });
      }
    } finally {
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
          input.garmentImages.map(({ shelf, original }) =>
            createGarmentReferenceCollage(shelf, original),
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
