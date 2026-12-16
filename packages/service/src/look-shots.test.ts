import assert from 'node:assert/strict';
import test from 'node:test';

import { lookPrompt } from './look-prompts.js';
import { computeShotWeights, isLookShot, pickShot, shotStyle, type ShotWeight } from './look-shots.js';

const weight = (shot: string, value: number): ShotWeight => ({
  style: 'street', shot, likes: 0, recent: false, hidden: value === 0, weight: value, chance: 0,
});

test('shots are drawn by weight and hidden ones never', () => {
  const weights = [weight('street-low-wide', 0), weight('street-walking', 1), weight('street-crossing', 3)];
  assert.equal(pickShot(weights, 'street', undefined, () => 0.2), 'street-walking');
  assert.equal(pickShot(weights, 'street', undefined, () => 0.3), 'street-crossing');
  for (let i = 0; i < 20; i++) assert.notEqual(pickShot(weights, 'street'), 'street-low-wide');
  assert.equal(shotStyle('street-crossing'), 'street');
  assert.equal(isLookShot('studio-backdrop'), false);
});

test('another perspective never repeats the current shot', () => {
  const weights = [weight('street-walking', 5), weight('street-crossing', 0)];
  assert.equal(pickShot(weights, 'street', 'street-walking'), 'street-crossing');
});

test('computeShotWeights applies likes, recent, and hidden rules without a database', () => {
  const weights = computeShotWeights({
    likesByShot: new Map([['street-walking', 2]]),
    recentShots: new Set(['street-crossing']),
    hiddenShots: ['street-low-wide'],
  });
  const byShot = new Map(weights.map((w) => [w.shot, w]));
  assert.equal(byShot.get('street-low-wide')!.weight, 0);
  assert.equal(byShot.get('street-walking')!.weight, 2);
  assert.equal(byShot.get('street-crossing')!.weight, 0.35);
});

test('the picked shot becomes the camera sentence of the prompt', () => {
  const concept = { activity: 'waiting for a friend', scene: 'a street corner', mood: 'easy', framing: 'full-body' as const, shot: 'street-low-wide' };
  const item = [{ name: 'Grey sweatpants', category: 'pants', colors: ['grey'] }];
  assert.match(lookPrompt(concept, item, null, true, { style: 'street' }), /Camera: Shot from low, about knee height/);
  assert.doesNotMatch(lookPrompt({ ...concept, shot: undefined }, item, null, true, { style: 'street' }), /Camera:/);
});
