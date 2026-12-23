import { randomUUID } from 'node:crypto';

import {
  generateAuthenticationOptions,
  generateRegistrationOptions,
  verifyAuthenticationResponse,
  verifyRegistrationResponse,
  type AuthenticationResponseJSON,
  type AuthenticatorTransport,
  type PublicKeyCredentialCreationOptionsJSON,
  type PublicKeyCredentialRequestOptionsJSON,
  type RegistrationResponseJSON,
} from '@simplewebauthn/server';

import { createMeteredAccount, type AuthenticatedAccount } from './auth.js';
import type { Database } from './database.js';
import { withTransaction } from './database.js';

export type PasskeyConfig = {
  // The domain passkeys are bound to. It must serve
  // /.well-known/apple-app-site-association and /.well-known/assetlinks.json.
  rpId: string;
  rpName: string;
  // Origins a ceremony may come from: `https://<rpId>` for iOS and
  // `android:apk-key-hash:<base64url SHA-256 of the signing cert>` per
  // Android signing key.
  origins: string[];
};

export type { AuthenticationResponseJSON, RegistrationResponseJSON };

const challengeLifetimeMs = 5 * 60_000;

export type PasskeyCeremony<Options> = { challengeId: string; options: Options };

async function storeChallenge(
  database: Database,
  purpose: 'register' | 'sign-in',
  challenge: string,
  accountId: string | null,
): Promise<string> {
  const id = randomUUID();
  // Ceremonies the client abandoned are cleared here instead of by a job.
  await database.query('DELETE FROM passkey_challenges WHERE expires_at < now()');
  await database.query(
    `INSERT INTO passkey_challenges (id, purpose, challenge, account_id, expires_at)
     VALUES ($1, $2, $3, $4, $5)`,
    [id, purpose, challenge, accountId, new Date(Date.now() + challengeLifetimeMs)],
  );
  return id;
}

// Each challenge answers exactly one ceremony: it is deleted on first use,
// whether the answer verifies or not.
async function consumeChallenge(
  database: Database,
  purpose: 'register' | 'sign-in',
  id: string,
): Promise<{ challenge: string; accountId: string | null } | null> {
  const result = await database.query<{ challenge: string; account_id: string | null }>(
    `DELETE FROM passkey_challenges
     WHERE id = $1 AND purpose = $2 AND expires_at > now()
     RETURNING challenge, account_id`,
    [id, purpose],
  );
  const row = result.rows[0];
  return row ? { challenge: row.challenge, accountId: row.account_id } : null;
}

// Starts creating a new account with a passkey. The account only exists once
// finishPasskeyRegistration verified the passkey.
export async function startPasskeyRegistration(
  database: Database,
  config: PasskeyConfig,
): Promise<PasskeyCeremony<PublicKeyCredentialCreationOptionsJSON>> {
  const accountId = randomUUID();
  const options = await generateRegistrationOptions({
    rpName: config.rpName,
    rpID: config.rpId,
    // Shown in the password manager. Without an email, a short piece of the
    // account ID tells two wardrobes apart.
    userName: `${config.rpName} ${accountId.slice(0, 8)}`,
    userDisplayName: config.rpName,
    userID: new TextEncoder().encode(accountId),
    attestationType: 'none',
    authenticatorSelection: { residentKey: 'required', userVerification: 'required' },
  });
  const challengeId = await storeChallenge(database, 'register', options.challenge, accountId);
  return { challengeId, options };
}

// Verifies the new passkey and creates its account. Returns null when the
// challenge is unknown, expired, or the response does not verify.
export async function finishPasskeyRegistration(
  database: Database,
  config: PasskeyConfig,
  input: { challengeId: string; response: RegistrationResponseJSON },
): Promise<AuthenticatedAccount | null> {
  const pending = await consumeChallenge(database, 'register', input.challengeId);
  if (!pending?.accountId) return null;

  let credential;
  try {
    const verification = await verifyRegistrationResponse({
      response: input.response,
      expectedChallenge: pending.challenge,
      expectedOrigin: config.origins,
      expectedRPID: config.rpId,
      requireUserVerification: true,
    });
    if (!verification.verified) return null;
    credential = verification.registrationInfo.credential;
  } catch {
    return null;
  }

  const accountId = pending.accountId;
  return withTransaction(database, async (client) => {
    const account = await createMeteredAccount(client, accountId, null);
    await client.query(
      `INSERT INTO passkey_credentials (id, account_id, public_key, counter, transports)
       VALUES ($1, $2, $3, $4, $5)`,
      [
        credential.id,
        account.id,
        Buffer.from(credential.publicKey),
        credential.counter,
        credential.transports ?? [],
      ],
    );
    return account;
  });
}

// Starts a sign-in. No credentials are listed: the device offers the
// passkeys it holds for this domain.
export async function startPasskeySignIn(
  database: Database,
  config: PasskeyConfig,
): Promise<PasskeyCeremony<PublicKeyCredentialRequestOptionsJSON>> {
  const options = await generateAuthenticationOptions({
    rpID: config.rpId,
    userVerification: 'required',
  });
  const challengeId = await storeChallenge(database, 'sign-in', options.challenge, null);
  return { challengeId, options };
}

// Returns the account the passkey belongs to, or null when the challenge,
// the credential, or the signature does not check out, or the account is
// disabled.
export async function finishPasskeySignIn(
  database: Database,
  config: PasskeyConfig,
  input: { challengeId: string; response: AuthenticationResponseJSON },
): Promise<AuthenticatedAccount | null> {
  const pending = await consumeChallenge(database, 'sign-in', input.challengeId);
  if (!pending) return null;

  const stored = await database.query<{
    id: string;
    public_key: Buffer;
    counter: string;
    transports: string[];
    account_id: string;
    email: string | null;
    disabled: boolean;
  }>(
    `SELECT credential.id, credential.public_key, credential.counter, credential.transports,
            account.id AS account_id, account.email, account.disabled_at IS NOT NULL AS disabled
     FROM passkey_credentials credential JOIN accounts account ON account.id = credential.account_id
     WHERE credential.id = $1`,
    [input.response.id],
  );
  const row = stored.rows[0];
  if (!row || row.disabled) return null;

  let newCounter;
  try {
    const verification = await verifyAuthenticationResponse({
      response: input.response,
      expectedChallenge: pending.challenge,
      expectedOrigin: config.origins,
      expectedRPID: config.rpId,
      requireUserVerification: true,
      credential: {
        id: row.id,
        publicKey: new Uint8Array(row.public_key),
        counter: Number(row.counter),
        transports: row.transports as AuthenticatorTransport[],
      },
    });
    if (!verification.verified) return null;
    newCounter = verification.authenticationInfo.newCounter;
  } catch {
    return null;
  }

  await database.query(
    'UPDATE passkey_credentials SET counter = $2, last_used_at = now() WHERE id = $1',
    [row.id, newCounter],
  );
  return { id: row.account_id, email: row.email };
}
