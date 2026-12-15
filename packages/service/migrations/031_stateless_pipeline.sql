-- Rebuild FORM backend as a stateless AI pipeline.
-- Preserve historical numeric cost summaries before dropping user-content tables.
-- Keep only accounts, account_identities, sessions, credit_ledger, and
-- numeric-only generation_cost_events.

CREATE TABLE IF NOT EXISTS generation_cost_events (
  id uuid PRIMARY KEY,
  account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('detection', 'wardrobe', 'character-sheet', 'look')),
  cost_microunits bigint NOT NULL CHECK (cost_microunits >= 0),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS generation_cost_events_account_created_idx
  ON generation_cost_events (account_id, created_at);

-- Backfill numeric-only historical costs if the legacy tables exist.
DO $$
BEGIN
  IF to_regclass('public.detection_attempts') IS NOT NULL THEN
    INSERT INTO generation_cost_events (id, account_id, kind, cost_microunits, created_at)
    SELECT gen_random_uuid(), account_id, 'detection', cost_microunits, COALESCE(finished_at, created_at)
    FROM detection_attempts
    WHERE cost_microunits IS NOT NULL AND cost_microunits >= 0;
  END IF;
  IF to_regclass('public.generation_attempts') IS NOT NULL THEN
    INSERT INTO generation_cost_events (id, account_id, kind, cost_microunits, created_at)
    SELECT gen_random_uuid(), account_id, 'wardrobe', cost_microunits, COALESCE(finished_at, created_at)
    FROM generation_attempts
    WHERE cost_microunits IS NOT NULL AND cost_microunits >= 0;
  END IF;
  IF to_regclass('public.character_sheets') IS NOT NULL THEN
    INSERT INTO generation_cost_events (id, account_id, kind, cost_microunits, created_at)
    SELECT gen_random_uuid(), account_id, 'character-sheet', cost_microunits, COALESCE(finished_at, created_at)
    FROM character_sheets
    WHERE cost_microunits IS NOT NULL AND cost_microunits >= 0;
  END IF;
  IF to_regclass('public.looks') IS NOT NULL THEN
    INSERT INTO generation_cost_events (id, account_id, kind, cost_microunits, created_at)
    SELECT gen_random_uuid(), account_id, 'look', cost_microunits, COALESCE(finished_at, created_at)
    FROM looks
    WHERE state = 'ready' AND cost_microunits IS NOT NULL AND cost_microunits >= 0;
  END IF;
END $$;

DROP TABLE IF EXISTS idempotency_commands CASCADE;
DROP TABLE IF EXISTS remote_image_jobs CASCADE;
DROP TABLE IF EXISTS look_collection_entries CASCADE;
DROP TABLE IF EXISTS look_collection_items CASCADE;
DROP TABLE IF EXISTS look_collections CASCADE;
DROP TABLE IF EXISTS look_items CASCADE;
DROP TABLE IF EXISTS looks CASCADE;
DROP TABLE IF EXISTS character_sheets CASCADE;
DROP TABLE IF EXISTS try_on_photos CASCADE;
DROP TABLE IF EXISTS look_shot_preferences CASCADE;
DROP TABLE IF EXISTS item_traits CASCADE;
DROP TABLE IF EXISTS item_warmth CASCADE;
DROP TABLE IF EXISTS shelf_image_versions CASCADE;
DROP TABLE IF EXISTS generation_attempts CASCADE;
DROP TABLE IF EXISTS detection_proposals CASCADE;
DROP TABLE IF EXISTS detection_attempts CASCADE;
DROP TABLE IF EXISTS wardrobe_items CASCADE;
DROP TABLE IF EXISTS source_photos CASCADE;
DROP TABLE IF EXISTS private_assets CASCADE;
