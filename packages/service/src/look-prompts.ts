import type {
  LookConcept,
  LookOccasion,
  LookReason,
  LookStyle,
  PipelineProposeLooksRequest,
  SupportedCategory,
} from '@form/contracts';
import sharp from 'sharp';

import type { CatalogProvider, Warmth } from './catalog-provider.js';
import {
  buildOutfits,
  pickAnchor,
  pickProposals,
  similarOutfit,
  warmthClash,
  type PieceUsage,
} from './look-proposals.js';
import { pickShot, shotPrompt, type ShotWeight } from './look-shots.js';
import type { OutfitRanker, RankedPiece } from './outfit-ranker.js';

export const lookModel = 'gpt-image-2.5-flare';
export const lookPlannerModel = 'gpt-5.4-mini';
export const lookPromptVersion = 'real-camera-identity-v7';
export const tryOnPromptVersion = 'try-on-v3';

// Feed cards show looks at phone width, so the multi-megabyte PNG original is
// shrunk to a WebP of this width for them.
const feedWidth = 800;

export async function compressFeedWebp(original: Uint8Array): Promise<Buffer> {
  return sharp(original)
    .resize({ width: feedWidth, withoutEnlargement: true })
    .webp({ quality: 82 })
    .toBuffer();
}

export async function compressShelfPreviewWebp(transparentPng: Uint8Array): Promise<Buffer> {
  return sharp(transparentPng)
    .resize({ width: 400, height: 400, fit: 'inside', withoutEnlargement: true })
    .webp({ quality: 82 })
    .toBuffer();
}

// Which part of the body a `selected`-completion photo frames, derived from
// the selected categories. Null means the selection spans the body or needs
// full framing (e.g. a dress, or top + pants).
export type LookFocus = 'upper' | 'lower' | 'feet';

const upperCategories = new Set(['top', 'jacket', 'coat', 'hat', 'scarf', 'bag', 'accessory']);
const lowerCategories = new Set(['pants', 'skirt']);

export function lookFocus(categories: string[]): LookFocus | null {
  if (!categories.length) return null;
  if (categories.every((category) => category === 'shoes')) return 'feet';
  if (categories.every((category) => upperCategories.has(category))) return 'upper';
  if (categories.every((category) => lowerCategories.has(category) || category === 'shoes'))
    return 'lower';
  return null;
}

function slotOf(category: SupportedCategory) {
  if (category === 'pants' || category === 'skirt') return 'lower';
  if (category === 'jacket' || category === 'coat') return 'outer';
  return category;
}

export function normalizeAutomaticLookItems(
  itemIds: string[],
  candidates: Array<{ id: string; category: SupportedCategory }>,
  exactItemIds: string[],
) {
  const byId = new Map(candidates.map((item) => [item.id, item]));
  const exact = new Set(exactItemIds);
  const exactCategories = new Set(
    exactItemIds.map((id) => byId.get(id)?.category).filter(Boolean),
  );
  const automaticDress = itemIds.some((id) => !exact.has(id) && byId.get(id)?.category === 'dress');
  const useDress =
    !exactCategories.has('top') &&
    !exactCategories.has('pants') &&
    !exactCategories.has('skirt') &&
    automaticDress;
  const used = new Set<string>();
  const result: string[] = [];
  for (const id of [
    ...itemIds.filter((id) => exact.has(id)),
    ...itemIds.filter((id) => !exact.has(id)),
  ]) {
    if (used.has(id)) continue;
    const item = byId.get(id);
    if (!item) continue;
    const { category } = item;
    if (exact.has(id)) {
      used.add(id);
      used.add(slotOf(category));
      result.push(id);
      continue;
    }
    if (useDress && (category === 'top' || category === 'pants' || category === 'skirt')) continue;
    if (!useDress && category === 'dress') continue;
    const slot = slotOf(category);
    if (used.has(slot)) continue;
    used.add(id);
    used.add(slot);
    result.push(id);
  }
  return result;
}

export function candidatesForLookPlan<T extends { id: string }>(
  candidates: T[],
  exactItemIds: string[],
  completeWithWardrobe: boolean,
): T[] {
  if (completeWithWardrobe) return candidates;
  const exact = new Set(exactItemIds);
  return candidates.filter((item) => exact.has(item.id));
}

export function recentForLookPlan(
  recent: Array<{ itemIds: string[]; concept: LookConcept | null }>,
  exactItemIds: string[],
) {
  if (!exactItemIds.length) return recent;
  const exact = new Set(exactItemIds);
  return recent.filter((look) => look.itemIds.some((id) => exact.has(id)));
}

const lookStylePrompts: Record<
  LookStyle,
  (concept: LookConcept, framing: string | null) => string
> = {
  candid: (c, framing) =>
    `Create one photorealistic 4:5 snapshot as if a friend casually took it on an iPhone while the referenced person was ${c.activity}, in ${c.scene}. ${framing ?? `${c.framing} framing.`} Keep the moment casual and avoid runway staging. Preserve the primary identity photo's head angle, gaze, and expression; looking toward the camera is allowed when the reference does.`,
  street: (c, framing) =>
    `Create one photorealistic 4:5 outfit photo that a friend took on an iPhone of the referenced person in ${c.scene}, casually posing for a fit pic while ${c.activity}. ${framing ?? 'Full-body framing, head to shoes, slightly off-centre, with a slightly tilted horizon.'} Smartphone look: deep depth of field with the background mostly in focus and typical phone processing, no telephoto compression or creamy bokeh.`,
  mirror: (c, framing) =>
    `Create one photorealistic 4:5 mirror selfie: the referenced person holds a smartphone and photographs their reflection in a mirror in ${c.scene}. ${framing ? `In the mirror: ${framing}` : 'The phone partly covers one side of the face. Show the full outfit in the mirror, head to shoes.'} Casual real-world surroundings.`,
};

const flashLight =
  'a direct on-camera flash like a compact point-and-shoot or Fujifilm X100 at night: hard flash on the person, crisp flash shadows behind them, the background falling off into darkness with warm ambient light, visible film-like grain, and a hint of motion blur';

function lookLighting(occasion: string | null) {
  if (occasion === 'party' || occasion === 'night-out') return `Light it with ${flashLight}.`;
  if (occasion) return 'Use natural available light as it happens, with no added studio lighting.';
  return `If the scene is at night or at an indoor event, light it with ${flashLight}. Otherwise use natural available light.`;
}

const unpolished =
  'It must look like a real, unretouched snapshot, not an AI image: natural skin texture, sensor noise or grain, framing that is a little off with the horizon slightly crooked, a stranger or an object cut off at the edge, some motion blur, blown highlights or crushed shadows where the camera would clip. The person stands or moves; they are not seated. Avoid cinematic color grading, creamy bokeh, perfect composition, studio lighting, retouched skin, perfect symmetry, and any commercial, editorial or stock-photo look.';

export const lookCameras = {
  iphone:
    'Shot on an iPhone main camera by a friend: deep depth of field, typical phone HDR and sharpening, slightly flat colors, nothing staged.',
  flash:
    'Shot on a Fujifilm X100 with the built-in flash fired directly, also in daylight: hard frontal flash, a crisp flash shadow behind the person, slightly blown skin highlights, punchy colors, visible grain.',
} as const;
export type LookCamera = keyof typeof lookCameras;

export function pickCamera(
  occasion: string | null,
  random: () => number = Math.random,
): LookCamera {
  if (occasion === 'party' || occasion === 'night-out') return 'flash';
  return random() < 0.5 ? 'flash' : 'iphone';
}

const lookFocusFraming: Record<LookFocus, string> = {
  upper:
    'Frame from about the waist up so the referenced garments fill the frame; nothing below the waist is visible.',
  lower:
    'Frame from the waist down to the feet so the referenced garments fill the frame; the face and upper body stay out of frame.',
  feet: 'Frame close on the lower legs and feet so the referenced shoes fill the frame; the upper body stays out of frame.',
};

export type GarmentPromptItem = {
  name: string;
  category: string;
  colors: string[];
  kind?: string | null;
};

function describeGarments(items: GarmentPromptItem[]) {
  return items.map((i) => `${i.name} (${i.kind ?? i.category}; ${i.colors.join(', ')})`).join('; ');
}

const garmentPairing = `Each view pairs a narrow, clean generated shelf view on the left with the larger cropped original photo on the right. Treat the original photo as the ground truth for colors, material, texture, construction, and distinctive details; use the shelf view to clarify its complete silhouette. Every view is scaled to fill its cell, so cell size says nothing about garment size: take each garment's real length, volume, and fit when worn from the original photo, and keep long or bulky pieces such as coats as long and voluminous as they are there.`;

// The garment board holds the user's own source photos, often from the same
// shoot as the base photo, so the model tends to copy the board's grid. The
// prompt states the single-photo output first and fences the board off as a
// reference sheet.
export function tryOnPrompt(items: GarmentPromptItem[]) {
  const garments = describeGarments(items);
  const references =
    items.length > 1
      ? `The second reference is a reference sheet, not a layout: one ordered board of clothing items. Its cells are row-major, from left to right and then top to bottom, matching this order: ${items.map((item, index) => `${index + 1}. ${item.name}`).join('; ')}. ${garmentPairing} Use each cell only for its matching item.`
      : `The second reference is a reference sheet, not a layout: it shows the clothing item. ${garmentPairing}`;
  return `Output exactly one single photograph: one person, one moment, one continuous frame. Recreate the first reference as one new photorealistic 4:5 photo that matches it closely: the same person, face, hairstyle, build, pose, framing, camera angle, background, light, and photo quality. Change only the clothes: the person now wears ${garments}, each replacing what they wore in that category in the first reference. ${references} The sheet only tells you what the garments look like. Its grid, cells, cut-outs, people, and backgrounds must never appear in the output. The referenced items are faithful in color, material, and details and sit naturally on the pose. No grids, split frames, side-by-side views, repeated people, collage panels, borders, text, or watermarks.`;
}

export function lookPrompt(
  concept: LookConcept,
  items: GarmentPromptItem[],
  identityNote: string | null,
  completeWithWardrobe: boolean,
  {
    style = 'candid',
    focus = null,
    occasion = null,
  }: {
    style?: LookStyle;
    focus?: LookFocus | null;
    occasion?: string | null;
  } = {},
) {
  const garments = describeGarments(items);
  const garmentInstruction =
    completeWithWardrobe || focus
      ? `Dress the person in exactly these referenced major garments: ${garments}.`
      : `Dress the person in these referenced garments: ${garments}.`;
  const completion = focus
    ? 'Do not add other visible garments; only a plain, neutral base layer such as a simple T-shirt is allowed where skin would otherwise show.'
    : completeWithWardrobe
      ? 'Do not invent other major garments; plain incidental basics such as socks are allowed.'
      : 'Complete the outfit with coherent unreferenced garments where needed. Do not replace, restyle, hide, or obscure any referenced garment.';
  const garmentReferences =
    items.length > 1
      ? `The final garment reference is one ordered board. Its cells are row-major, from left to right and then top to bottom, matching this garment order: ${items.map((item, index) => `${index + 1}. ${item.name}`).join('; ')}. ${garmentPairing} Use each cell only for its matching garment.`
      : `The final reference shows the garment. ${garmentPairing}`;
  return `The first reference shows the person whose identity must be preserved. It may be a single photo or a card containing several photos of the same person. Ignore background people and partial faces at the edges. For a single photo, use that photo as the primary identity reference. For a card, choose the photo with the clearest unobstructed face as the primary identity reference, regardless of its position in the card. Preserve its actual expression, whether smiling, laughing, or neutral; do not impose a preferred expression. Use the other photos only to confirm identity details, not to blend their expressions or head angles. Preserving the exact facial likeness of the person in this reference card is the highest priority. Use the original photos as the ground truth for identity. Preserve their facial proportions, face shape, jaw, cheeks, eyes, nose, mouth, hairline, facial hair, glasses when present, natural asymmetry, skin texture, and body proportions. Do not beautify, slim, symmetrize, or redesign their face. Copy the primary identity photo's head angle, gaze, and facial expression. Vary the outfit, body stance, and surroundings while keeping those facial details stable. Never borrow a face or identity from the clothing references. Use it only for identity, not for its clothes, layout, or background.${identityNote ? ` Additional identity details: ${identityNote}.` : ''} ${garmentReferences} ${lookStylePrompts[style](concept, focus ? lookFocusFraming[focus] : null)}${shotPrompt(concept.shot) ? ` Camera: ${shotPrompt(concept.shot)}` : ''} ${concept.camera ? lookCameras[concept.camera] : lookLighting(occasion)} ${unpolished} Mood of the scene: ${concept.mood}. The activity, camera shot, and mood describe the body and surroundings only. If they suggest laughing, looking down or away, or turning the head differently from the primary identity photo, adapt them to preserve that photo's head angle, gaze, and expression. ${garmentInstruction} Every referenced garment must be fully visible and faithful to its reference. ${completion} Avoid ${style === 'mirror' ? '' : 'selfies, '}illustrations, text, watermarks, and collages in the output. Keep the background free of readable lettering: no café menus, chalkboards, shop signs, posters, or storefront text. Where such surfaces appear naturally, keep them blank, out of focus, or turned away. Shoes, trousers, skirts, and dresses must never be cropped when selected.`;
}

export function upgradeLookPrompt(itemCount: number) {
  return `Recreate the first reference image with improved detail as one photorealistic 4:5 image. Preserve its composition, pose, outfit, person, lighting and background. The second reference is the original identity card and is the ground truth for facial likeness. Prioritize matching this person exactly: preserve facial proportions, face shape, eyes, nose, mouth, hairline, facial hair, glasses, and natural asymmetry. Correct any facial drift in the first image using this card; do not beautify or redesign the face. ${itemCount > 1 ? 'The final reference is an ordered garment board whose cells match the garments in the requested order. Each cell contains a paired shelf view and original garment photo.' : 'The final reference shows the garment and is only for fabric and construction detail.'} Do not change the scene or add garments, text, watermarks or collage panels.`;
}

export type StatelessProposal = {
  itemIds: string[];
  concept: LookConcept | null;
  reasons: LookReason[];
};

function computeUsage(
  recentLooks: Array<{ itemIds: string[] }>,
): Map<string, PieceUsage> {
  const usage = new Map<string, PieceUsage>();
  const latestThree = new Set(recentLooks.slice(0, 3).flatMap((l) => l.itemIds));
  for (const look of recentLooks) {
    for (const id of look.itemIds) {
      const current = usage.get(id) ?? { uses: 0, recent: latestThree.has(id) };
      usage.set(id, { uses: current.uses + 1, recent: current.recent });
    }
  }
  return usage;
}

/**
 * Stateless proposal generator: preserves both the fast local-builder +
 * ranker path (for wardrobe completion) and the LLM planner path (when ranker
 * is unavailable or completion != 'wardrobe').
 */
export async function composeStatelessProposals(
  input: PipelineProposeLooksRequest,
  deps: {
    provider: CatalogProvider;
    outfitRanker?: OutfitRanker;
    signal?: AbortSignal;
  },
): Promise<StatelessProposal[]> {
  const excluded = new Set(input.excludedItemIds);
  const exact = new Set(input.exactItemIds);
  const pool = input.candidates.filter((item) => !excluded.has(item.id) || exact.has(item.id));
  const usage = computeUsage(input.recentLooks);
  const occasion: LookOccasion | null = input.occasion ?? null;

  const hasCore = (items: Array<{ category: string }>) => {
    const cats = new Set(items.map((i) => i.category));
    return cats.has('dress') || (cats.has('top') && (cats.has('pants') || cats.has('skirt')));
  };
  const isValidOutfit = (itemIds: string[]) => {
    if (itemIds.length === 0) return false;
    const byId = new Map(pool.map((item) => [item.id, item]));
    const pieces = itemIds
      .map((id) => byId.get(id))
      .filter((item): item is NonNullable<typeof item> => item != null);
    if (pieces.length !== itemIds.length) return false;
    if (input.categories.some((cat) => !pieces.some((p) => p.metadata.category === cat))) {
      return false;
    }
    if (
      input.exactItemIds.length === 0 &&
      input.categories.length === 0 &&
      !hasCore(pieces.map((p) => ({ category: p.metadata.category })))
    ) {
      return false;
    }
    return true;
  };

  // Fast path: build candidate outfits + rank them when completion === 'wardrobe' and ranker is present.
  if (input.completion === 'wardrobe' && deps.outfitRanker) {
    const built = buildOutfits({
      pool: pool.map((item) => ({
        id: item.id,
        category: item.metadata.category,
        warmth: item.warmth ?? null,
        uses: usage.get(item.id)?.uses ?? 0,
        createdAt: item.createdAt ? new Date(item.createdAt) : new Date(),
      })),
      exactItemIds: input.exactItemIds,
      categories: input.categories,
      usage,
      tries: Math.max(40, input.count * 16),
    }).filter((o) => isValidOutfit(o.itemIds));

    if (built.length > 0) {
      const byId = new Map(pool.map((item) => [item.id, item]));
      const rankedPieces: RankedPiece[][] = built.map((outfit) =>
        outfit.itemIds
          .map((id) => byId.get(id))
          .filter((item): item is NonNullable<typeof item> => item != null)
          .map((item) => ({
            name: item.metadata.name,
            category: item.metadata.category,
            colors: item.metadata.colors,
            ...(item.warmth && item.kind && item.formality
              ? { traits: { warmth: item.warmth, kind: item.kind, formality: item.formality } }
              : {}),
          })),
      );
      const ranking = await deps.outfitRanker({
        outfits: rankedPieces,
        occasion,
        liked: input.likedOutfits,
        signal: deps.signal,
      });
      const scores = ranking?.scores ?? built.map(() => 1);
      const avoid = [
        ...input.siblingLooks.map((l) => l.itemIds),
        ...input.recentLooks.map((l) => l.itemIds),
      ];
      const picked = pickProposals({
        outfits: built,
        scores,
        count: input.count,
        exactItemIds: input.exactItemIds,
        avoid,
      });
      return picked.map((outfit) => {
        const repeatsRecent = input.recentLooks.some((look) =>
          similarOutfit(look.itemIds, outfit.itemIds, input.exactItemIds),
        );
        const reasons: LookReason[] = [
          ...(input.exactItemIds.length
            ? [{ kind: 'your-pick' as const, itemIds: input.exactItemIds }]
            : []),
          ...(outfit.anchor?.reason && outfit.itemIds.includes(outfit.anchor.itemId)
            ? [outfit.anchor.reason]
            : []),
          ...(occasion ? [{ kind: 'occasion' as const, occasion }] : []),
        ];
        if (!repeatsRecent && reasons.length < 2) reasons.push({ kind: 'fresh' });
        return { itemIds: outfit.itemIds, concept: null, reasons };
      });
    }
  }

  // LLM planner path (used when no ranker is configured, or for model/selected completion).
  const completeWithWardrobe = input.completion === 'wardrobe';
  const planningCandidates = candidatesForLookPlan(
    pool,
    input.exactItemIds,
    completeWithWardrobe,
  );
  const siblings: Array<{ itemIds: string[]; concept: LookConcept | null }> = [
    ...input.siblingLooks,
  ];
  const proposals: StatelessProposal[] = [];

  for (let index = 0; index < input.count; index += 1) {
    const anchor =
      completeWithWardrobe && !input.categories.length
        ? pickAnchor({
            candidates: planningCandidates.map((item) => ({
              id: item.id,
              category: item.metadata.category,
              createdAt: item.createdAt ? new Date(item.createdAt) : new Date(),
            })),
            usage,
            exactItemIds: input.exactItemIds,
            siblingItemIds: siblings.flatMap((s) => s.itemIds),
          })
        : null;

    const warmthById = new Map<string, Warmth | undefined>(
      planningCandidates.map((item) => [item.id, item.warmth]),
    );
    const fixed = [...input.exactItemIds, ...(anchor ? [anchor.itemId] : [])].map((id) => ({
      warmth: warmthById.get(id),
    }));
    const seasonal = planningCandidates.filter(
      (item) =>
        input.exactItemIds.includes(item.id) ||
        !warmthClash([...fixed, { warmth: item.warmth }]),
    );

    const shotId = pickShot(input.shotWeights as ShotWeight[], input.style);
    const planned = await deps.provider.planLook({
      candidates: seasonal.map((item) => ({
        id: item.id,
        metadata: item.metadata,
        ...(item.warmth ? { warmth: item.warmth } : {}),
        ...(item.kind ? { kind: item.kind } : {}),
        ...(item.formality ? { formality: item.formality } : {}),
      })),
      recent: recentForLookPlan(input.recentLooks, input.exactItemIds),
      ...(siblings.length ? { siblings: recentForLookPlan(siblings, input.exactItemIds) } : {}),
      ...(anchor ? { anchorItemId: anchor.itemId } : {}),
      exactItemIds: input.exactItemIds,
      categories: input.categories,
      occasion,
      style: input.style,
      shots: [{ id: shotId, description: shotPrompt(shotId)! }],
      model: lookPlannerModel,
      signal: deps.signal,
    });

    const concept: LookConcept = {
      ...planned.concept,
      ...(input.style === 'mirror' ? {} : { camera: pickCamera(occasion) }),
    };
    const itemIds = normalizeAutomaticLookItems(
      planned.itemIds,
      planningCandidates.map((c) => ({ id: c.id, category: c.metadata.category })),
      input.exactItemIds,
    );
    const repeatsRecent = input.recentLooks.some((look) =>
      similarOutfit(look.itemIds, itemIds, input.exactItemIds),
    );
    const reasons: LookReason[] = [
      ...(input.exactItemIds.length
        ? [{ kind: 'your-pick' as const, itemIds: input.exactItemIds }]
        : []),
      ...(anchor?.reason && itemIds.includes(anchor.itemId) ? [anchor.reason] : []),
      ...(occasion ? [{ kind: 'occasion' as const, occasion }] : []),
    ];
    if (!repeatsRecent && reasons.length < 2) reasons.push({ kind: 'fresh' });

    siblings.push({ itemIds, concept });
    proposals.push({ itemIds, concept, reasons });
  }

  return proposals;
}
