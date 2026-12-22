-- Store purchases (RevenueCat) book credits as `purchase` rows. The store
-- event ID makes each webhook delivery book at most once.
ALTER TABLE credit_ledger DROP CONSTRAINT credit_ledger_reason_check;
ALTER TABLE credit_ledger ADD CONSTRAINT credit_ledger_reason_check
  CHECK (reason IN ('signup', 'grant', 'job', 'refund', 'purchase'));

ALTER TABLE credit_ledger ADD COLUMN store_event_id text;

CREATE UNIQUE INDEX credit_ledger_store_event_unique ON credit_ledger (store_event_id)
  WHERE store_event_id IS NOT NULL;
