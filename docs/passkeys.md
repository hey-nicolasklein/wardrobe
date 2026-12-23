# Passkey sign-in

New users can create an account with a passkey only. The account has no email
and no recovery route: the passkey, synced by iCloud Keychain or Google Password
Manager, is the only key. Deleting the account removes its passkeys on the
server.

## How it works

| Step | Call |
| --- | --- |
| Create account | `POST /v1/auth/passkey/register/options`, then `POST /v1/auth/passkey/register` |
| Sign in | `POST /v1/auth/passkey/sign-in/options`, then `POST /v1/auth/passkey/sign-in` |

Each options call stores a single-use challenge (`passkey_challenges`, 5 minutes).
The account and its row in `passkey_credentials` are only created once the
passkey verifies. New accounts are metered and get the signup credits, so
account creation is limited to 5 per client address and hour.

## Turning it on

Passkeys are bound to one domain, the relying party ID. Both platforms fetch
the association files from that domain on **port 443**:

- `https://<domain>/.well-known/apple-app-site-association`
- `https://<domain>/.well-known/assetlinks.json`

nginx serves both from `deploy/public/.well-known`. Today they name
`stargate.stork-platy.ts.net`, whose port 443 is tailnet only
(`docs/public-access.md`). Apple's CDN cannot reach it there, so passkeys stay
off until that host is public on 443 or a custom domain replaces it. Changing
the domain means changing it in three places: `PASSKEY_RP_ID`, the
`webcredentials:` entry in `apps/mobile/ios/Runner/Runner.entitlements`, and
the host serving `.well-known`. Existing passkeys stop working after a domain
change.

1. API env (`.env.production`):
   - `PASSKEY_RP_ID=<domain>`
   - `PASSKEY_ORIGINS=https://<domain>,android:apk-key-hash:<hash>` with one
     Android entry per signing key. The hash is the base64url SHA-256 of the
     certificate without padding.
2. App build: `PASSKEY_SIGN_IN=true` in the env JSON.
3. Android: add the Play app signing key's SHA-256 (Play Console → App
   integrity) to `assetlinks.json` and `PASSKEY_ORIGINS`. Store builds are
   signed with that key, not the upload key.

Known keys:

| Package | Key | SHA-256 | `android:apk-key-hash:` |
| --- | --- | --- | --- |
| `de.nicolasklein.form` | Upload key | `FC:A1:03:…:AE:07` | `_KEDF7m1UMp29E67AeQnfPInU7SVIW2PRuuffh7Wrgc` |
| `de.nicolasklein.form.dev` | Debug key on Nico's Mac | `AB:C8:76:…:52:22` | `q8h2gz-Q64EqpenOIKiaIw64rhL_QFMoIxYevaQzUiI` |
| `de.nicolasklein.form` | Play app signing key | missing | missing |
