import assert from 'node:assert/strict';
import test from 'node:test';

import {
  apiErrorSchema,
  accountCredentialsSchema,
  garmentDetectionSchema,
  pipelineGenerateLookPayloadSchema,
  pipelineJobStatusResponseSchema,
  pipelineProposeLooksRequestSchema,
  pipelineShelfImagePayloadSchema,
  signInRequestSchema,
} from './index.js';

const id = 'opaque-id-0123456789abcdef';

test('accepts a normalized detection inside the source frame', () => {
  const result = garmentDetectionSchema.safeParse({
    id,
    name: 'Navy overshirt',
    category: 'jacket',
    colors: ['navy'],
    boundingBox: { x: 120, y: 80, width: 700, height: 850 },
  });

  assert.equal(result.success, true);
});

test('rejects a normalized detection extending beyond the source frame', () => {
  const result = garmentDetectionSchema.safeParse({
    id,
    name: 'Navy overshirt',
    category: 'jacket',
    colors: ['navy'],
    boundingBox: { x: 900, y: 80, width: 200, height: 850 },
  });

  assert.equal(result.success, false);
});

test('defaults shelf image pipeline payload to low quality at 816 square', () => {
  const payload = pipelineShelfImagePayloadSchema.parse({
    metadata: {
      name: 'Navy overshirt',
      category: 'jacket',
      colors: ['navy'],
      notes: null,
    },
  });

  assert.equal(payload.quality, 'low');
  assert.equal(payload.size, '816x816');
  assert.equal(payload.boundingBox, null);
  assert.equal(payload.feedback, null);
});

test('accepts feedback for a shelf image refinement', () => {
  const payload = pipelineShelfImagePayloadSchema.parse({
    metadata: {
      name: 'Navy overshirt',
      category: 'jacket',
      colors: ['navy'],
      notes: null,
    },
    feedback: 'Proportionen stimmen nicht. Details fehlen.',
  });
  assert.equal(payload.feedback, 'Proportionen stimmen nicht. Details fehlen.');
});

test('keeps error categories actionable and payloads strict', () => {
  const result = apiErrorSchema.safeParse({
    category: 'conflict',
    code: 'stale-record-version',
    message: 'The item changed on another device.',
    retryable: false,
    unexpected: true,
  });

  assert.equal(result.success, false);
});

test('accepts token sign-ins with or without the legacy transport and rejects cookies', () => {
  const credentials = { email: 'owner@example.test', password: 'secret' };
  assert.equal(signInRequestSchema.safeParse(credentials).success, true);
  assert.equal(signInRequestSchema.safeParse({ ...credentials, transport: 'token' }).success, true);
  assert.equal(signInRequestSchema.safeParse({ ...credentials, transport: 'cookie' }).success, false);
});

test('shares administrator and sign-in credential limits', () => {
  assert.equal(
    accountCredentialsSchema.safeParse({
      email: 'not-an-email',
      password: 'long-enough-password',
    }).success,
    false,
  );
  assert.equal(
    accountCredentialsSchema.safeParse({
      email: 'owner@example.test',
      password: 'x'.repeat(257),
    }).success,
    false,
  );
});

test('validates propose-looks and generate-look pipeline payloads', () => {
  const propose = pipelineProposeLooksRequestSchema.parse({
    candidates: [
      {
        id: 'item-1',
        metadata: { name: 'White Tee', category: 'top', colors: ['white'], notes: null },
      },
    ],
  });
  assert.equal(propose.count, 3);
  assert.equal(propose.style, 'candid');
  assert.equal(propose.completion, 'wardrobe');

  const generate = pipelineGenerateLookPayloadSchema.parse({
    mode: 'inspiration',
    garments: [
      { id: 'item-1', name: 'White Tee', category: 'top', colors: ['white'] },
    ],
  });
  assert.equal(generate.quality, 'low');
  assert.equal(generate.size, '768x960');
  assert.equal(generate.preserveComposition, false);

  const status = pipelineJobStatusResponseSchema.safeParse({
    jobId: id,
    kind: 'detect',
    status: 'running',
  });
  assert.equal(status.success, true);
});
