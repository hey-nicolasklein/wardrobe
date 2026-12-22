import type { ItemTraits } from './catalog-provider.js';

export type RankedPiece = {
  name: string;
  category: string;
  colors: string[];
  traits?: Omit<ItemTraits, 'brand'>;
};

export type OutfitRanking = {
  // One per outfit, higher is better.
  scores: number[];
  model: string;
  usage: { inputTokens: number; outputTokens: number };
};

// A look the user filed into a Sammlung, named after it, e.g. "Büro".
export type LikedOutfit = { collection: string; outfit: RankedPiece[] };

/**
 * Scores outfits by how well they work and, given [liked] outfits, how close
 * they come to the user's taste. Null when no score is available, so callers
 * keep their own order.
 */
export type OutfitRanker = (input: {
  outfits: RankedPiece[][];
  occasion: string | null;
  liked?: LikedOutfit[];
  signal?: AbortSignal;
}) => Promise<OutfitRanking | null>;

const coherenceLevels = [
  'Clashing: the pieces fight in style, formality, season or color',
  'Workable but unremarkable',
  'A coherent everyday outfit',
  'A strong, intentional outfit a stylist would put together',
];
const occasionLevels = [
  'Wrong for the occasion',
  'Passable for the occasion',
  'A good fit for the occasion',
];
const tasteLevels = [
  'Unlike anything in liked_outfits',
  'Shares a little with liked_outfits',
  'Close to the style of liked_outfits',
];
// Up to three questions per outfit keep a chunk well below the 400 questions
// one Decisions request allows.
const outfitsPerRequest = 20;

type DecisionsResponse = {
  model: string;
  answers: { name?: string; score?: number }[];
  usage: { input_tokens: number; output_tokens: number };
};

/**
 * Ranks outfits with OpenAI's Decisions API: one score question per outfit for
 * coherence, with an occasion one for occasion fit, and with liked outfits one
 * for taste. Only names, categories, colors and traits leave the server, never
 * photos. Sends chunks of [outfitsPerRequest] outfits in parallel, gives up
 * after [timeoutMs] and returns null on any failure.
 */
export function createOpenAIOutfitRanker(
  apiKey: string,
  baseUrl = 'https://api.openai.com/v1',
  timeoutMs = 5_000,
): OutfitRanker {
  return async ({ outfits, occasion, liked, signal }) => {
    if (!outfits.length) return null;
    const taste = liked?.length ? liked : null;
    const timeout = AbortSignal.timeout(timeoutMs);
    const question = (name: string, outfit: RankedPiece[], text: string, levels: string[]) => ({
      type: 'score',
      name,
      instructions: [
        { type: 'input_text', text },
        { type: 'input_json', data: { outfit } },
      ],
      levels: levels.map((label) => ({ label })),
    });
    const scoreChunk = async (chunk: RankedPiece[][]) => {
      const questions = chunk.flatMap((outfit, index) => [
        question(
          `coherence-${index}`,
          outfit,
          'How well do the pieces in `outfit` work together as one outfit a person would actually wear, in color, style, formality and season?',
          coherenceLevels,
        ),
        ...(occasion
          ? [question(`occasion-${index}`, outfit, 'How well does `outfit` suit `occasion`?', occasionLevels)]
          : []),
        ...(taste
          ? [
              question(
                `taste-${index}`,
                outfit,
                'The person filed `liked_outfits` into collections of their own, named in each `collection`. How close does `outfit` come to their taste in color, formality and style?',
                tasteLevels,
              ),
            ]
          : []),
      ]);
      const response = await fetch(`${baseUrl}/decisions`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${apiKey}`, 'Content-Type': 'application/json' },
        signal: signal ? AbortSignal.any([signal, timeout]) : timeout,
        body: JSON.stringify({
          model: 'gpt-6-luna',
          input: [
            {
              role: 'user',
              content: [
                { type: 'input_json', data: { occasion, ...(taste ? { liked_outfits: taste } : {}) } },
              ],
            },
          ],
          questions,
        }),
      });
      if (!response.ok) throw new Error(`OpenAI Decisions answered ${response.status}`);
      const body = (await response.json()) as DecisionsResponse;
      const answers = new Map(body.answers.map((answer) => [answer.name, answer.score]));
      // Every score on a 0..1 scale, weighing the same. A refusal counts as 0.
      const level = (name: string, levels: string[]) => (answers.get(name) ?? 0) / (levels.length - 1);
      const scores = chunk.map((_, index) => {
        const parts = [level(`coherence-${index}`, coherenceLevels)];
        if (occasion) parts.push(level(`occasion-${index}`, occasionLevels));
        if (taste) parts.push(level(`taste-${index}`, tasteLevels));
        return parts.reduce((sum, part) => sum + part, 0) / parts.length;
      });
      return { scores, model: body.model, usage: body.usage };
    };
    try {
      const chunks: RankedPiece[][][] = [];
      for (let start = 0; start < outfits.length; start += outfitsPerRequest)
        chunks.push(outfits.slice(start, start + outfitsPerRequest));
      const answered = await Promise.all(chunks.map(scoreChunk));
      return {
        scores: answered.flatMap((chunk) => chunk.scores),
        model: answered[0]!.model,
        usage: {
          inputTokens: answered.reduce((sum, chunk) => sum + chunk.usage.input_tokens, 0),
          outputTokens: answered.reduce((sum, chunk) => sum + chunk.usage.output_tokens, 0),
        },
      };
    } catch (error) {
      console.error('Outfit ranking failed, keeping the closet order.', error);
      return null;
    }
  };
}
