import { randomUUID } from 'node:crypto';

import type { Database } from './database.js';

// Credits each store product books. Product IDs match App Store Connect and
// the RevenueCat products. The subscription books its allowance on the first
// purchase and on every renewal. Credits never expire.
export const productCredits: Record<string, number> = {
  form_pro_monthly: 150,
  form_credits_100: 100,
};

// RevenueCat event types that book credits. Cancellations, expirations, and
// billing issues book nothing: credits already granted stay.
const grantingEvents = new Set(['INITIAL_PURCHASE', 'RENEWAL', 'NON_RENEWING_PURCHASE']);

// The fields of a RevenueCat webhook event that booking needs.
export type StoreEvent = {
  id: string;
  type: string;
  product_id?: string | null;
  app_user_id?: string | null;
  original_app_user_id?: string | null;
  aliases?: string[] | null;
  environment?: string | null;
};

export type StoreEventOutcome =
  | { booked: true; accountId: string; credits: number }
  | {
      booked: false;
      reason: 'not-granting' | 'sandbox' | 'unknown-product' | 'unknown-account' | 'duplicate';
    };

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Books the credits of one RevenueCat event. The app logs in to RevenueCat
// with our account ID, so the account is the first user ID on the event that
// names an existing account. Replays of the same event ID book nothing.
// TestFlight and Xcode purchases are sandbox purchases nobody pays for, so
// they book credits only with `grantSandbox`.
export async function bookStoreEvent(
  database: Database,
  event: StoreEvent,
  options: { grantSandbox: boolean },
): Promise<StoreEventOutcome> {
  if (!grantingEvents.has(event.type)) return { booked: false, reason: 'not-granting' };
  if (event.environment === 'SANDBOX' && !options.grantSandbox)
    return { booked: false, reason: 'sandbox' };
  const credits = event.product_id ? productCredits[event.product_id] : undefined;
  if (!credits) return { booked: false, reason: 'unknown-product' };

  const candidates = [event.app_user_id, event.original_app_user_id, ...(event.aliases ?? [])]
    .filter((id): id is string => typeof id === 'string' && uuidPattern.test(id));
  if (candidates.length === 0) return { booked: false, reason: 'unknown-account' };
  const account = await database.query<{ id: string }>(
    'SELECT id FROM accounts WHERE id = ANY($1::uuid[])',
    [candidates],
  );
  const accountId = candidates.find((id) => account.rows.some((row) => row.id === id));
  if (!accountId) return { booked: false, reason: 'unknown-account' };

  const inserted = await database.query(
    `INSERT INTO credit_ledger (id, account_id, delta, reason, note, store_event_id)
     VALUES ($1, $2, $3, 'purchase', $4, $5)
     ON CONFLICT DO NOTHING`,
    [
      randomUUID(),
      accountId,
      credits,
      `${event.product_id} ${event.type}${event.environment === 'SANDBOX' ? ' sandbox' : ''}`,
      event.id,
    ],
  );
  if (inserted.rowCount === 0) return { booked: false, reason: 'duplicate' };
  return { booked: true, accountId, credits };
}
