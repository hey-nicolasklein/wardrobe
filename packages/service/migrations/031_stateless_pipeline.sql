-- Rebuild FORM backend as a stateless AI pipeline.
-- Drop all user-content, image-asset, and worker-queue tables.
-- Keep only accounts, account_identities, sessions, and credit_ledger,
-- plus a numeric-only generation_cost_events table for weekly cost visibility.

DROP TABLE IF EXISTS idempotency_commands CASCADE;
DROP TABLE IF EXISTS remote_image_jobs CASCADE;
DROP TABLE IF EXISTS look_collection_items CASCADE;
DROP TABLE IF EXISTS look_collections CASCADE;
DROP TABLE IF EXISTS look_items CASCADE;
DROP TABLE IF EXISTS looks CASCADE;
DROP TABLE IF EXISTS character_sheets CASCADE;
DROP TABLE IF EXISTS try_on_photos CASCADE;
DROP TABLE IF EXISTS look_shot_preferences CASCADE;
DROP TABLE IF EXISTS item_traits CASCADE;
DROP TABLE IF EXISTS shelf_image_versions CASCADE;
DROP TABLE IF EXISTS generation_attempts CASCADE;
DROP TABLE IF EXISTS detection_proposals CASCADE;
DROP TABLE IF EXISTS detection_attempts CASCADE;
DROP TABLE IF EXISTS wardrobe_items CASCADE;
DROP TABLE IF EXISTS source_photos CASCADE;
DROP TABLE IF EXISTS private_assets CASCADE;

CREATE TABLE IF NOT EXISTS generation_cost_events (
  id uuid PRIMARY KEY,
  account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('detection', 'wardrobe', 'character-sheet', 'look')),
  cost_microunits bigint NOT NULL CHECK (cost_microunits >= 0),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS generation_cost_events_account_created_idx
  ON generation_cost_events (account_id, created_at);
