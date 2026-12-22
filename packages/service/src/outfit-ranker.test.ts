import assert from 'node:assert/strict';
import test from 'node:test';

import { createOpenAIOutfitRanker } from './outfit-ranker.js';

const shirt = { name: 'Oxford shirt', category: 'top', colors: ['white'] };
const chinos = { name: 'Chinos', category: 'bottom', colors: ['beige'] };

test('OpenAI ranker asks one score per outfit and criterion and averages them on 0..1', async (t) => {
  let sent: { model: string; questions: { name: string; levels: unknown[] }[] } | undefined;
  t.mock.method(globalThis, 'fetch', async (url: string, init: RequestInit) => {
    assert.equal(url, 'https://decisions.test/v1/decisions');
    sent = JSON.parse(init.body as string);
    return Response.json({
      model: 'gpt-6-luna',
      answers: [
        { type: 'score', name: 'coherence-0', score: 3 },
        { type: 'score', name: 'occasion-0', score: 1 },
        { type: 'score', name: 'coherence-1', score: 0 },
        { type: 'refusal', refusal: 'no' },
      ],
      usage: { input_tokens: 400, output_tokens: 0 },
    });
  });

  const ranker = createOpenAIOutfitRanker('key', 'https://decisions.test/v1');
  const ranking = await ranker({ outfits: [[shirt, chinos], [shirt]], occasion: 'Büro' });

  assert.equal(sent?.model, 'gpt-6-luna');
  assert.deepEqual(
    sent?.questions.map((question) => question.name),
    ['coherence-0', 'occasion-0', 'coherence-1', 'occasion-1'],
  );
  // (3/3 + 1/2) / 2 and (0/3 + missing) / 2
  assert.deepEqual(ranking?.scores, [0.75, 0]);
  assert.deepEqual(ranking?.usage, { inputTokens: 400, outputTokens: 0 });
});

test('OpenAI ranker returns null when the API fails, so callers keep their order', async (t) => {
  t.mock.method(globalThis, 'fetch', async () => new Response('nope', { status: 500 }));
  t.mock.method(console, 'error', () => {});

  const ranking = await createOpenAIOutfitRanker('key')({ outfits: [[shirt]], occasion: null });

  assert.equal(ranking, null);
});
