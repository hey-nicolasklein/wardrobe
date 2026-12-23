-- Passkey sign-in. A passkey account has no email and no recovery route: the
-- passkey, synced by the platform's password manager, is the only key.
ALTER TABLE accounts ALTER COLUMN email DROP NOT NULL;

CREATE TABLE passkey_credentials (
  -- The WebAuthn credential ID, base64url.
  id text PRIMARY KEY,
  account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
  public_key bytea NOT NULL,
  counter bigint NOT NULL DEFAULT 0,
  transports text[] NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now(),
  last_used_at timestamptz
);

CREATE INDEX passkey_credentials_account_id_idx ON passkey_credentials (account_id);

-- One row per started ceremony, deleted when the client answers it. For
-- registration, account_id is the ID the account will get once the passkey is
-- verified, so it does not reference accounts yet.
CREATE TABLE passkey_challenges (
  id uuid PRIMARY KEY,
  purpose text NOT NULL CHECK (purpose IN ('register', 'sign-in')),
  challenge text NOT NULL,
  account_id uuid,
  expires_at timestamptz NOT NULL
);
