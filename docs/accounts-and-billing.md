# Accounts, credits, and billing

Status as of 2026-12-22. Target: a few thousand users at most, a few hundred in
the first months. Build what holds at that size, and keep every step replaceable.

## Decisions

| Topic | Decision | Why |
| --- | --- | --- |
| Identity | Keep our own sessions. Add Apple and Google as sign-in methods by verifying their ID tokens. | No auth vendor, no per-user fees, and no identity data outside our database. |
| Providers | Sign in with Apple and Google. Password stays for CLI/admin accounts. | Apple requires its own sign-in once Google is offered (App Review 4.8). |
| Dev sign-in | `POST /v1/auth/dev` behind `DEV_SIGN_IN=true`, button only in Flutter debug builds. | Simulators never go through Apple or Google. |
| Metering | Credits in an append-only ledger. Plans and packs only grant credits. | Pricing stays data. The backend only asks "enough credits?". |
| Private deployment | The auto-login `PERSONAL_ACCOUNT_ID` mode is gone (2026-09-27). Nico's stargate account is a normal metered account with a password. | One code path for everyone, and credits get tested on real data. |
| Rate limits | In-memory per IP on auth routes. At most 5 active jobs per metered account. | Enough for one API instance. |

## What is built

**Schema** (`packages/service/migrations/017_identities_and_credits.sql`)
- `account_identities`: `(provider, subject)` is unique. Providers are `apple`, `google`, `dev`.
- `accounts.password_hash` is now nullable. New `accounts.metered` column.
- `credit_ledger`: the balance is `SUM(delta)`. Reasons are `signup`, `grant`, `job`, `refund`. Each job gets at most one charge and one refund.

**Identity** (`packages/service/src/auth.ts`)
- `createIdentityTokenVerifier` checks tokens against Apple's and Google's public keys (JWKS), issuer, audience, and a verified email.
- `signInWithIdentity` finds or creates the account. A verified email that matches an existing account links the identity to it. New accounts are metered and get `signupCredits` (40).

**Credits** (`packages/service/src/credits.ts`, `jobs.ts`)
- Charges happen in `enqueueJob`. Every generation passes through it, so there is one enforcement point.
- A replayed idempotency key is not charged again.
- A job that ends in `failed` is refunded in `failJob` and `recoverExpiredLeases`. Retries of the same job cost nothing extra.
- Costs are `jobCreditCost`: detection 0, shelf image 1, look 2, character sheet 2.

**API** (`apps/api/src/app.ts`)
- `POST /v1/auth/apple`, `POST /v1/auth/google` with `{ idToken }`. Sessions are bearer tokens; `transport: 'token'` is still accepted from older builds.
- `POST /v1/auth/dev` with `{ email }`, only when `DEV_SIGN_IN=true`.
- `GET /v1/credits` returns `{ metered, balance }`.
- `DELETE /v1/account` deletes all records and S3 objects. Returns 403 in personal mode, 409 while a job is running.
- Errors: `402 insufficient-credits`, `429 too-many-active-jobs`, `429 rate-limited` (10 auth POSTs per IP and minute).
- Config: `APPLE_CLIENT_IDS`, `GOOGLE_CLIENT_IDS`, `DEV_SIGN_IN`.

**Flutter** (`apps/mobile`)
- `SessionStore` keeps the token in Keychain/Keystore. `FormApi` attaches it as a Bearer header, only for our own API host.
- `SignInPage` is shown by the connection gate on `missingSession`. It offers Apple (iOS), Google (if client IDs are set), and the dev sign-in in debug builds.
- The Settings account section has sign-out and account deletion. The wardrobe reset stays hidden for signed-in accounts.

## Developing without Apple

1. Set `DEV_SIGN_IN=true` in `apps/api/.env.local`, then restart `npm run dev:api`.
2. Run the app in debug and tap **Sign in without password**. The email field chooses the account, so `a@form.local` and `b@form.local` are two separate test users.
   `npm run dev:seed [-- <email>]` fills that account's Schrank with the 23 real catalog pieces the app bundles for onboarding (default `dev@form.local`). Running it again adds nothing.
3. To set or reset a budget, e.g. to test running out of credits:
   `DATABASE_URL=… npm run accounts:credits -- <email> <balance>`. On stargate run the same
   CLI inside the API container: `docker exec form-production-api-1 node --import tsx packages/service/src/cli/set-credits.ts <email> <balance>`.

## Test data snapshots

`npm run accounts:snapshot -- export <email> <dir>` writes one account with all records and
images into `<dir>`. `import <dir>` recreates it in the database and bucket from the env
(`FORM_ENV`, default `.env.services.local`; override `DATABASE_URL`/`S3_BUCKET` for the dev
`form` database). Import refuses an existing account and never overwrites.

Snapshots live in the git-ignored `snapshots/` folder. They hold real photos, so they stay
out of Git. `snapshots/nico-2026-09-27` is Nico's stargate wardrobe (45 pieces, 41 looks),
also imported into the local `form` database.

Never set `DEV_SIGN_IN` on a reachable host. The API logs a warning at startup when it is on.

## Setup still needed for real sign-in

**Apple**
- In Xcode, go to Runner → Signing & Capabilities and add **Sign in with Apple** for both flavors. Automatic signing registers the capability.
- `APPLE_CLIENT_IDS=de.nicolasklein.form,de.nicolasklein.form.dev`.
- An Apple Services ID is only needed later, for web or Android Apple sign-in.

**Google** (Google Cloud Console, free)
- Create OAuth clients: one iOS (bundle ID), one Android (package plus SHA-1 per signing key), and one Web ("server client").
- iOS: add the reversed iOS client ID as a URL scheme in `ios/Runner/Info.plist`.
- App config: `GOOGLE_IOS_CLIENT_ID` and `GOOGLE_SERVER_CLIENT_ID` in `.env.<flavor>.json`.
- API: `GOOGLE_CLIENT_IDS=<ios client id>,<web client id>`. Android tokens carry the web client ID as their audience.

## Store purchases (RevenueCat)

Built 2026-12-22. iOS only for now.

| Product ID | Type | Credits | Price |
| --- | --- | --- | --- |
| `form_pro_monthly` | Auto-renewing subscription, 1 month | 150 per purchase and renewal | €2.99 |
| `form_credits_100` | Consumable | 100 | €2.99 |

- The app logs in to RevenueCat with our account ID (`StoreRepository`). Purchases show on
  Settings → Credits when `REVENUECAT_IOS_API_KEY` is set in the app's env file.
- RevenueCat calls `POST /v1/billing/revenuecat` with the Authorization header set to
  `REVENUECAT_WEBHOOK_AUTH`. `bookStoreEvent` (`packages/service/src/billing.ts`) books a
  `purchase` ledger row for `INITIAL_PURCHASE`, `RENEWAL` and `NON_RENEWING_PURCHASE`.
  The RevenueCat event ID is unique in the ledger, so retries book nothing.
- Credits never expire. Cancellations and expirations book nothing. Store refunds are not
  taken back yet.
- Sandbox purchases (TestFlight, Xcode) are free for testers. They book credits only with
  `REVENUECAT_SANDBOX_CREDITS=true`. Keep it off on production except while testing.
- The app polls `/v1/credits` for up to 30 seconds after a purchase until the balance grows.

### Setup checklist

Products are tied to the production bundle ID `de.nicolasklein.form`, so the development
flavor shows no offers. Test purchases with a TestFlight build and a sandbox tester.

1. Sign the Paid Apps agreement and add bank and tax details:
   <https://appstoreconnect.apple.com/business>
2. Join the Small Business Program (15% instead of 30%):
   <https://developer.apple.com/app-store/small-business-program/>
3. In App Store Connect, open FORM (`6819834922`) → Monetization:
   - Subscriptions: group "FORM Pro", product `form_pro_monthly`, 1 month, €2.99.
   - In-App Purchases: consumable `form_credits_100`, €2.99.
   - Each needs a display name, a description and a review screenshot of Settings → Credits.
4. Create an In-App Purchase key under Users and Access → Integrations → In-App Purchase:
   <https://appstoreconnect.apple.com/access/integrations/api/subs>
5. Create the RevenueCat project and add the App Store app with bundle ID
   `de.nicolasklein.form` and the key from step 4: <https://app.revenuecat.com/signup>
6. In RevenueCat, import both products and create the `default` offering with a monthly
   package (`form_pro_monthly`) and a custom package (`form_credits_100`). Make it current.
   No entitlement is needed; the server books credits.
7. Copy the iOS public SDK key (`appl_…`) into `REVENUECAT_IOS_API_KEY` in
   `apps/mobile/.env.production.json`.
8. Add a webhook under Integrations → Webhooks with the URL
   `https://stargate.stork-platy.ts.net:8443/v1/billing/revenuecat` and a random
   Authorization header value. Put the same value into `REVENUECAT_WEBHOOK_AUTH` in
   `.env.production` on stargate.
9. Paste RevenueCat's App Store Server Notifications URL into App Store Connect → App
   Information, so renewals reach RevenueCat right away.
10. Create a sandbox tester: <https://appstoreconnect.apple.com/access/users/sandbox>

## Unit economics (measured)

Real costs from the production backup of 2026-12-15 (51 shelf images, 126 looks):

| Action | Credits | Low quality | Medium | High |
| --- | --- | --- | --- | --- |
| Detection | 0 | ~$0.001 | | |
| Shelf image | 1 | ~$0.013 | | ~$0.087 (up to $0.20) |
| Look | 2 | ~$0.020 | ~$0.050 | |

- At low quality 1 credit costs about €0.012 of API spend.
- Of every euro a customer pays, about €0.71 arrives (19% VAT, 15% Apple small business).
- So a credit must sell for at least ~€0.017 to break even when every credit is used.
- Pro at €2.99 for 150 credits keeps €2.13 and costs at most €1.80. A typical active
  month (10 pieces, 30 looks, ~70 credits) costs about €0.85.
- Credits cost the same at every quality, the API does not. So only `tester` accounts may
  pick medium or high quality or the large look size. The API holds everyone else at low
  (`canChooseQuality`), and the app hides the pickers. Mark a tester with
  `npm run accounts:tester -- <email> on`.

## Next steps

1. **Credit visibility in the app.** Show the balance from `/v1/credits` in Settings and the composer, and map 402 to a clear upgrade message.
2. **RevenueCat.** Built for iOS, see above. Android needs the Play products and the Android SDK key. RevenueCat is free up to $2.5k monthly tracked revenue, then 1%.
3. **Public host.** stargate stays private. For real users:
   - Hetzner VPS (~€10–20/month) with Docker Compose (API, worker, web), managed or backed-up Postgres, and S3-compatible storage (Cloudflare R2 or Hetzner Object Storage, ~€5/month).
   - Caddy for TLS. Offsite nightly `pg_dump`.
   - Reverse proxy must set `X-Forwarded-For`, because the rate limiter trusts it.
4. **Legal.** Privacy policy, imprint, terms, and a data processing agreement with OpenAI. Photos of people are personal data under GDPR. Account deletion is already built.
5. **Email fallback.** If users ask for it, use one-time email codes rather than passwords, sent through Resend (free up to 3k/month). This avoids password reset flows.
6. **Hardening when traffic grows.**
   - Add a `nonce` to Apple and Google sign-in against token replay.
   - Move rate limits to Postgres or Redis once there are several API instances.
   - Expire old `sessions` rows.
   - Add an admin CLI for `grant` credits.

## Fixed costs

| Item | Cost |
| --- | --- |
| Apple Developer Program | $99/year |
| Google Play Console | $25 once |
| Hosting (next step 3) | ~€20–30/month |
| RevenueCat, Resend, Google OAuth | €0 at this size |

The real variable cost is the OpenAI API, and credits cap it per user.
