import { randomUUID } from 'node:crypto';

import type { Database } from './database.js';
import type { DetectionUsage, GenerationUsage } from './catalog-provider.js';

export type CatalogPricing = {
  effectiveDate: string;
  // USD microunits per 1,000,000 tokens (1 USD = 1,000,000 microunits).
  textInputPerMillionMicrounits: number;
  imageInputPerMillionMicrounits: number;
  imageOutputPerMillionMicrounits: number;
  detectionInputPerMillionMicrounits: number;
  detectionCachedInputPerMillionMicrounits: number;
  detectionCacheWriteInputPerMillionMicrounits: number;
  detectionOutputPerMillionMicrounits: number;
};

export const defaultCatalogPricing: CatalogPricing = {
  effectiveDate: '2026-04-06',
  textInputPerMillionMicrounits: 5_000_000,
  imageInputPerMillionMicrounits: 8_000_000,
  imageOutputPerMillionMicrounits: 32_000_000,
  detectionInputPerMillionMicrounits: 2_500_000,
  detectionCachedInputPerMillionMicrounits: 250_000,
  detectionCacheWriteInputPerMillionMicrounits: 0,
  detectionOutputPerMillionMicrounits: 15_000_000,
};

function componentCost(tokens: number, rate: number): number {
  return Math.ceil((tokens * rate) / 1_000_000);
}

export function calculateDetectionCostMicrounits(
  usage: DetectionUsage,
  pricing: CatalogPricing = defaultCatalogPricing,
): number {
  const uncachedInputTokens = Math.max(
    0,
    usage.inputTokens - usage.cachedInputTokens - usage.cacheWriteInputTokens,
  );
  return (
    componentCost(uncachedInputTokens, pricing.detectionInputPerMillionMicrounits) +
    componentCost(usage.cachedInputTokens, pricing.detectionCachedInputPerMillionMicrounits) +
    componentCost(usage.cacheWriteInputTokens, pricing.detectionCacheWriteInputPerMillionMicrounits) +
    componentCost(usage.outputTokens, pricing.detectionOutputPerMillionMicrounits)
  );
}

export function calculateCostMicrounits(
  usage: GenerationUsage,
  pricing: CatalogPricing = defaultCatalogPricing,
): number {
  return (
    componentCost(usage.textInputTokens, pricing.textInputPerMillionMicrounits) +
    componentCost(usage.imageInputTokens, pricing.imageInputPerMillionMicrounits) +
    componentCost(usage.outputTokens, pricing.imageOutputPerMillionMicrounits)
  );
}

export type CostEventKind = 'detection' | 'wardrobe' | 'character-sheet' | 'look';

export async function recordCostEvent(
  database: Database,
  input: { accountId: string; kind: CostEventKind; costMicrounits: number },
): Promise<void> {
  await database.query(
    `INSERT INTO generation_cost_events (id, account_id, kind, cost_microunits)
     VALUES ($1, $2, $3, $4)`,
    [randomUUID(), input.accountId, input.kind, Math.max(0, Math.round(input.costMicrounits))],
  );
}

function weekToRange(week?: string): { start: Date; end: Date } | null {
  if (!week) return null;
  const match = /^(\d{4})-W(\d{2})$/.exec(week);
  if (!match) return null;
  const year = Number(match[1]);
  const weekNumber = Number(match[2]);
  if (weekNumber < 1 || weekNumber > 53) return null;
  const jan4 = new Date(Date.UTC(year, 0, 4));
  const jan4Day = jan4.getUTCDay() || 7;
  const monday = new Date(jan4);
  monday.setUTCDate(jan4.getUTCDate() - (jan4Day - 1) + (weekNumber - 1) * 7);
  const end = new Date(monday);
  end.setUTCDate(monday.getUTCDate() + 7);
  return { start: monday, end };
}

export async function generationCosts(database: Database, accountId: string, week?: string) {
  const range = weekToRange(week);
  const rows = range
    ? await database.query<{ kind: CostEventKind; total: string; count: string }>(
        `SELECT kind, COALESCE(SUM(cost_microunits), 0) AS total, COUNT(*) AS count
         FROM generation_cost_events
         WHERE account_id = $1 AND created_at >= $2 AND created_at < $3
         GROUP BY kind`,
        [accountId, range.start, range.end],
      )
    : await database.query<{ kind: CostEventKind; total: string; count: string }>(
        `SELECT kind, COALESCE(SUM(cost_microunits), 0) AS total, COUNT(*) AS count
         FROM generation_cost_events
         WHERE account_id = $1
         GROUP BY kind`,
        [accountId],
      );

  const byKind = new Map(
    rows.rows.map((row) => [row.kind, { total: Number(row.total), count: Number(row.count) }]),
  );
  const look = byKind.get('look') ?? { total: 0, count: 0 };
  const characterSheet = byKind.get('character-sheet') ?? { total: 0, count: 0 };
  const wardrobe = byKind.get('wardrobe') ?? { total: 0, count: 0 };
  const detection = byKind.get('detection') ?? { total: 0, count: 0 };

  return {
    lookTotalMicrounits: look.total,
    successfulLookCount: look.count,
    averageSuccessfulLookMicrounits: look.count > 0 ? Math.round(look.total / look.count) : 0,
    characterSheetTotalMicrounits: characterSheet.total,
    wardrobeTotalMicrounits: wardrobe.total,
    wardrobeRequestCount: wardrobe.count,
    detectionTotalMicrounits: detection.total,
    detectionRequestCount: detection.count,
  };
}
