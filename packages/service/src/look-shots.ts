import type { LookStyle } from '@form/contracts';

// Camera setups per photo style. The planner picks one that fits the planned
// activity and avoids recently used ones, so the feed varies without the user
// choosing a camera angle. The id lands in the look's concept, and the app
// shows it in the look menu. Facial expression and head angle stay grounded
// in the identity photo even when the body or camera setup varies.
export const lookShots = {
  candid: {
    'candid-mid-laugh': "A relaxed moment in conversation with someone just outside the frame. Use the primary identity photo's expression; only show a laugh if that photo already shows one.",
    'candid-over-shoulder': "The torso is angled away from the camera. Adapt the turn and camera position to keep the face at the primary identity photo's head angle.",
    'candid-walking-past': 'Caught mid-step walking past, shot slightly from the side from a few steps away, with a little motion blur in the hands and fabric.',
    'candid-waiting': 'Standing and waiting somewhere, at a crossing, a doorway or a platform edge, weight on one leg, shot from a few steps away.',
    'candid-busy-hands': 'The person is busy with something in their hands, like a coffee, phone, keys, or bag; keep the head angle and gaze from the primary identity photo.',
  },
  street: {
    'street-low-wide': "Shot from low, about knee height, on the iPhone's 0.5x wide lens, so the legs look long and the buildings lean in; keep the head angle and gaze from the primary identity photo, in hard sunlight with crisp shadows.",
    'street-walking': 'Shot at eye level while the person walks toward the camera mid-stride, with a little motion in the hands and fabric.',
    'street-side-lean': 'Shot from the side at chest height while the person leans against a wall, railing, or shop window, with the expression and head angle from the primary identity photo.',
    'street-crossing': 'Shot from the opposite curb while the person crosses the street, full body, with traffic and passers-by around.',
    'street-wide-scene': 'Shot from a few metres away so the person stands in the middle of the street scene, smaller in the frame, with the surroundings telling the story.',
  },
  mirror: {
    'mirror-straight': 'Standing straight on to the mirror, phone held at chest height.',
    'mirror-angled': 'Turned three-quarters to the mirror with one hip out, phone raised beside the face.',
    'mirror-step': 'Stepping toward the mirror with one foot forward, phone held low at the hip.',
  },
} as const satisfies Record<LookStyle, Record<string, string>>;

type ShotsByStyle = typeof lookShots;
export type LookShot = { [S in LookStyle]: keyof ShotsByStyle[S] }[LookStyle] & string;

const shotEntries = Object.entries(lookShots).flatMap(([style, shots]) =>
  Object.entries(shots).map(([id, description]) => ({ id, description, style: style as LookStyle })),
);

export const isLookShot = (value: string): value is LookShot =>
  shotEntries.some((entry) => entry.id === value);

export const shotStyle = (shot: string | undefined) =>
  shotEntries.find((entry) => entry.id === shot)?.style ?? null;

export const shotPrompt = (shot: string | undefined) =>
  shotEntries.find((entry) => entry.id === shot)?.description ?? null;

// How strongly hearts pull a shot type: each heart adds half the base weight,
// up to three times the base. Shots used in the last few looks drop to a third,
// so the feed keeps varying even around a favourite.
const likeBoost = 0.5;
const maxLikeBoost = 2;
const recentFactor = 0.35;

export type ShotWeight = {
  style: LookStyle;
  shot: string;
  likes: number;
  recent: boolean;
  hidden: boolean;
  weight: number;
  chance: number;
};

/**
 * Computes default or client-supplied shot weights without database queries.
 * Hidden shots weigh nothing unless all shots of a style are hidden.
 */
export function computeShotWeights(input?: {
  likesByShot?: Map<string, number>;
  recentShots?: Set<string>;
  hiddenShots?: string[];
}): ShotWeight[] {
  const likesByShot = input?.likesByShot ?? new Map<string, number>();
  const recentShots = input?.recentShots ?? new Set<string>();
  const hidden = input?.hiddenShots ?? [];
  return (Object.keys(lookShots) as LookStyle[]).flatMap((style) => {
    const entries = shotEntries.filter((entry) => entry.style === style);
    const allHidden = entries.every((entry) => hidden.includes(entry.id));
    const weighted = entries.map((entry) => {
      const likesCount = likesByShot.get(entry.id) ?? 0;
      const isHidden = hidden.includes(entry.id);
      const isRecent = recentShots.has(entry.id);
      const weight =
        isHidden && !allHidden
          ? 0
          : (1 + Math.min(likesCount * likeBoost, maxLikeBoost)) * (isRecent ? recentFactor : 1);
      return { style, shot: entry.id, likes: likesCount, recent: isRecent, hidden: isHidden, weight };
    });
    const total = weighted.reduce((sum, entry) => sum + entry.weight, 0);
    return weighted.map((entry) => ({ ...entry, chance: total ? entry.weight / total : 0 }));
  });
}

/**
 * Draws a shot of [style] by weight. [exclude] is left out, for "same outfit,
 * other perspective"; if nothing else has weight, any other shot of the style
 * is taken.
 */
export function pickShot(
  weights: ShotWeight[],
  style: LookStyle,
  exclude?: string,
  random: () => number = Math.random,
) {
  const effective = weights.length > 0 ? weights : computeShotWeights();
  const candidates = effective.filter((entry) => entry.style === style && entry.shot !== exclude);
  const weighted = candidates.filter((entry) => entry.weight > 0);
  const pool = weighted.length ? weighted : candidates.map((entry) => ({ ...entry, weight: 1 }));
  const total = pool.reduce((sum, entry) => sum + entry.weight, 0);
  let roll = random() * total;
  for (const entry of pool) {
    roll -= entry.weight;
    if (roll < 0) return entry.shot;
  }
  return pool[pool.length - 1]!.shot;
}
