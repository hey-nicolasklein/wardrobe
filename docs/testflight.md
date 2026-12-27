# TestFlight releases

App Store Connect app: **FORM: Outfit & Kleiderschrank**, Apple ID `6819834922`.
Production bundle ID: `de.nicolasklein.form`. First beta version: `0.1.0`, build `1`.
iPhone only, portrait, iOS 16 or later.

## Local configuration

`apps/mobile/.env.production.json` and
`apps/mobile/ios/Flutter/Signing.local.xcconfig` are ignored local files.
The production API is `https://stargate.stork-platy.ts.net:8443/`.
Set `APPLE_SIGN_IN` to `true`, `DEV_MODE` to `false`, and leave `DEV_EMAIL` and
`DEV_PASSWORD` empty. Dart defines are embedded in the shipped binary.

Signing uses the paid Nicolas Klein team, `4KAD6BZY57`. The old
`7S5WPJ9XT2` personal team cannot export App Store builds. Xcode → Settings →
Apple Accounts must be signed in to the paid team, with an Apple Distribution
certificate and permission to manage provisioning profiles. Native Apple sign-in
uses the `com.apple.developer.applesignin` entitlement.

When the Xcode account fails ("Failed to Use Accounts"), upload and build lookups
use the App Store Connect team API key `C78A959336` at
`.secrets/AuthKey_C78A959336.p8` in the repository root, together with the team's
issuer ID. `.secrets/` is git-ignored, so the key never enters a commit. It is
Nicolas's private key for private projects such as FORM, never for Ergosign apps.

## Repeatable release flow

Use the repo's [release-testflight skill](../.agents/skills/release-testflight/SKILL.md)
when asking an agent to release the next beta. It covers the local pipeline and
App Store Connect verification. Creating or using the instructions for planning
alone does not upload a build.

1. Review the intended mobile changes and backend compatibility.
2. Check App Store Connect for the next unused build number. Keep `0.1.0` for beta
   iterations; increase the marketing version when appropriate. Numbers are
   explicit so an interrupted upload cannot silently reuse a number.
3. From the repo root, run:

   ```sh
   npm run release:testflight -- --build-number 2 --check-only
   npm run release:testflight -- --build-number 2
   # To change the marketing version too:
   npm run release:testflight -- --build-number 3 --version 0.2.0
   ```

   These numbers are examples, not reservations. The current highest confirmed
   release is `0.1.0 (1)`; check Apple before each upload. The version arguments do
   not modify `pubspec.yaml`. Record the actual release in this guide.
4. The pipeline checks the production config/signing team, runs Flutter analysis
   and tests, builds the IPA, validates the exact archive, and uploads using the
   explicit paid team. It uses the working tree, so review unfinished edits first.
5. Wait for Apple to process the build, write build-specific **What to Test** notes,
   and verify the build and Nicolas's account in **FORM Internal**. Confirm the
   tester can install it. Internal releases need no Beta App Review.

For a local build without upload:

```sh
cd apps/mobile
bash tool/build-testflight.sh --build-name=0.1.0 --build-number=2
```

The archive is at `apps/mobile/build/ios/archive/Runner.xcarchive`; the exported
IPA is at `apps/mobile/build/ios/ipa/FORM.ipa`. The pipeline uses `xcodebuild`
rather than relying on Organizer's cached Personal Team label.
`ITSAppUsesNonExemptEncryption=false` declares standard platform encryption and
HTTPS. Revisit it if custom encryption is introduced.

After an interrupted or failed upload, first check whether Apple already has that
version/build. Resume processing checks for accepted uploads. Rebuild with a new
number for changed binaries; do not blindly repeat an upload.

This is a local pipeline on the signing Mac. A hosted CI pipeline would separately
need a macOS runner, App Store Connect API authentication, signing certificates and
profiles, and secret configuration. None of those credentials are stored in git.

After Apple processes the build, add it to an internal TestFlight group. Internal
testing does not require Beta App Review. External testing requires a complete beta
review contact, a dedicated review account with credits, and first-build review.
Do not use a personal wardrobe account as Apple's demo account.

The **FORM Internal** group is created, with automatic distribution disabled.
Nicolas Klein's App Store Connect account is added as its internal tester.
Build `0.1.0 (1)` is assigned to the group. App Store Connect confirms that
Nicolas installed it on an iPhone 17 running iOS 27.0.1.

## Beta information

The German beta description and feedback email have been saved in App Store Connect.
The description covers clothing intake, wardrobe management, looks, saved results,
and the internet/account requirements. Testers should focus on adding and editing
clothing, archive/restore, and creating/saving looks.

Before external review, supply a real privacy-policy URL, review contact phone
number, and dedicated demo credentials. No privacy-policy page currently exists
in this repository. Keep the public backend online during review; see
[public-access.md](public-access.md).

This first release is for **internal testing**. Beta App Review fields can remain
empty until external testing is requested.

## Verification on 2026-10-06

- `npm run verify:mobile`: analysis clean, all 181 tests passed.
- Production archive and App Store IPA export succeeded (IPA about 26 MB).
- IPA signature verified; paid team `4KAD6BZY57`, Apple sign-in entitlement,
  `beta-reports-active=true`, and `get-task-allow=false` confirmed.
- Public `/v1/meta` responded with contract version 5.
- Flutter reports the existing placeholder launch-image asset. This remains a
  presentation cleanup for a later build.

Build `0.1.0 (1)` was uploaded successfully on 2026-10-06 at 22:26 CEST.
Apple finished processing the package. The build is available for internal testing
and its installation is confirmed in FORM Internal.

The app record originally used `com.nicolasklein.form`. Before upload, it was
changed to `de.nicolasklein.form` to match the signed production app. The SKU
remains `com.nicolasklein.form`; it does not need to match the bundle identifier.
Apple's developer portal confirms that team `4KAD6BZY57` is enrolled as an
individual in the Apple Developer Program, renewing October 7, 2027. Xcode's
cached Personal Team label was stale; uploading through `xcodebuild` with the
explicit paid team succeeded.

## App icon

The icon source is `apps/mobile/assets/brand/icon.svg`. Run
`node apps/mobile/tool/generate-ios-icons.mjs` from the repo root after changing
it; this updates every PNG in the iOS `AppIcon.appiconset`, including the
1024px artwork Apple uses for TestFlight. The TestFlight build script also runs
the generator automatically. Install the root npm dependencies before building.
Native PNGs are opaque squares because iOS supplies the rounded corner mask.

The icon update originally changed only the web assets. The local archive for
`0.1.0 (1)` contains the old white F on green, matching the old native catalog.
A read-only App Store Connect check on 2026-10-06 also confirmed that the latest
processed build, `0.1.0 (2)`, serves the old icon artwork.
Updating web assets or TestFlight notes cannot change an uploaded binary's icon.
The corrected native assets need a new build number, upload, assignment to
FORM Internal, and installation through TestFlight.

## Icon-only release on 2026-10-07

Released **0.1.0 (3)** to **FORM Internal**. The build came from a detached
checkout of `bce9b3e3472a423cc4b532a5e2380a3265430517`, with only the 15 iOS
icon PNGs, `generate-ios-icons.mjs`, and its build hook applied. No unrelated
working-directory edits were copied into the release checkout.

- Flutter analysis passed and all 184 tests passed in the isolated checkout.
- Archive identity, paid signing team, signature, and Apple sign-in verified.
- The archive's launcher icon matched the new source PNG pixel-for-pixel.
- Exported IPA signature verified, with `beta-reports-active=true` and
  `get-task-allow=false`.
- Upload succeeded at 00:05 CEST. Apple completed processing without warnings
  or errors and serves the new hanger-and-F icon for this build.
- German **What to Test** notes saved; build assigned to the existing
  **FORM Internal** group. App Store Connect reports `IN_BETA_TESTING`.
- Nicolas's existing internal tester account remains in the group. Installation
  of build 3 on the physical phone has not been observed.

The pipeline stopped before upload because its `codesign` entitlement reader
expected stdout; this Xcode emitted the plist on stderr. The same archive was
verified directly and uploaded through `xcodebuild -exportArchive` with the paid
team; no rebuild or duplicate upload was needed.

The isolated checkout and archive are preserved at
`/tmp/form-icon-release-20261006`. Release scope and icon hashes are recorded in
`/tmp/form-icon-release-build-3-scope.json`.

## Release on 2026-10-23

Released **0.1.0 (4)** to the internal group, now named **Internal**, from `main`
at `0da8e90`. The backend went to stargate first as `0da8e90.182953`, with
migrations `029_look_kinds` and `030_detection_subject`.

- App Store Connect listed builds 1 to 3 before the upload, so 4 was unused.
- The build reached `VALID` about three minutes after upload and reports
  `IN_BETA_TESTING` for internal testers. German **What to Test** notes cover the
  full-screen intake, piece picking, black-bar trimming, drafts in the Schrank,
  the native context menu and looks as combinations.
- Nicolas's internal tester account is the group's only tester. Installation of
  build 4 on the physical phone has not been observed.

The entitlement check now asks `codesign` for `--xml`; without it this macOS
prints a human-readable dictionary that `plistlib` rejects. The Xcode account
upload failed with "Failed to Use Accounts", so the archive went up with the
team API key. The pipeline now uses that key whenever `.secrets/` holds it.

## Release on 2026-10-23, build 5

Released **0.1.0 (5)** to **Internal** from `main` at `d7b80de`. It adds the
"Datenschutz" entry under Settings → About, which opens
`https://stargate.stork-platy.ts.net:8443/privacy.html` in an in-app browser.

- App Store Connect listed builds 1 to 4 before the upload, so 5 was unused.
- The pipeline ran unattended and uploaded with the team API key from `.secrets/`.
- The build reached `VALID` about four minutes after upload and reports
  `IN_BETA_TESTING` for internal testers, with German **What to Test** notes.
- Installation on the physical phone has not been observed.

## Release on 2026-10-23, build 6

Released **0.1.0 (6)** to **Internal** from `main` at `c8d5396` (tag `v0.1.0+6`). It brings the
reworked empty states for new accounts: inviting garment scenes in the wardrobe,
wishlist, archive and Looks, a wishlist intake that saves pieces as wanting, and
a Create Look flow that explains missing pieces instead of failing.

- App Store Connect listed builds 1 to 5 before the upload, so 6 was unused.
- No backend deployment was needed. The app changes since build 5 are client
  only, and sign-in still sends `transport: 'token'`.
- The pipeline ran unattended and uploaded with the team API key from `.secrets/`.
- The build reached `VALID` about three minutes after upload and reports
  `IN_BETA_TESTING` for internal testers, with German **What to Test** notes.
- Installation of build 6 on the physical phone has not been observed.

## Release on 2026-12-15, build 7

Released **0.1.0 (7)** to **Internal** from `feat/stateless-pipeline` at `a8e7c81`.
It migrates FORM to local-first on-device storage (Drift SQLite + protected
app-support media) backed by the stateless AI pipeline (contract version 6).

- Pre-migration backup taken on stargate at
  `/home/Nicolas/backups/form-production/pre-stateless-migration/20261215T145603Z`
  (`postgres.dump` 441 KB, `object-storage.tar.gz` 391 MB).
- Backend deployed to stargate first as `a8e7c81.145703` (`web` + `api`, retiring
  `worker` and `object-storage`); `/v1/meta` reports contract version 6 and
  `/health/ready` reports `{"status":"ready","database":"up"}`.
- App Store Connect listed builds 1 to 6 before the upload, so 7 was unused.
- The pipeline ran unattended (`npm run release:testflight -- --build-number 7`)
  and uploaded with the team API key from `.secrets/`.
- Build `0.1.0 (7)` (`04ca742b-991c-4016-9aa8-fe7ae224a97b`) reached `VALID` in
  about three minutes, German **What to Test** notes were saved, and it is
  assigned to **Internal** (`IN_BETA_TESTING`) with Nicolas's existing tester
  account (`nicolasklein1998@gmail.com`). Installation on the physical phone has
  not been observed.

## Release on 2026-12-22, build 9

Released **0.1.0 (9)** to **Internal** from `main` at `e37a258`. It adds credit
purchases through RevenueCat (`REVENUECAT_IOS_API_KEY` in the ignored
`.env.production.json`), holds non-testers at low image quality, and links the
privacy policy at `https://nico.so/form/privacy`.

- Build 8 already existed in App Store Connect (uploaded 2026-12-15), so 9 was the
  next unused number.
- The backend went live first: stargate runs `e37a258` (`deploy/ship.sh api`), with
  `REVENUECAT_WEBHOOK_AUTH` set and `REVENUECAT_SANDBOX_CREDITS=true` for testing.
- Build `0.1.0 (9)` (`cf9992dc-cbaf-4d2e-bc43-cb7a80490da1`) reached `VALID` about
  three minutes after upload, with internal state `READY_FOR_BETA_TESTING`. It was
  added to FORM Internal by API and has German **What to Test** notes.
- Installation on the physical phone has not been observed.

## Release on 2026-12-22, build 10

Released **0.1.0 (10)** to **Internal** from `main` at `36f86da`. Weather comes from
Bright Sky (DWD data) for the current location only, with city and postcode search
removed. It also adds `NSLocationAlwaysAndWhenInUseUsageDescription`, which Apple
flagged on build 9 (ITMS-90683) because geolocator references the API.

- The app change needs no backend change. Stargate runs `0ead51c`, where outfit
  ranking moved to the OpenAI Decisions API and `TYPESAFE_API_KEY` was removed.
- Build `0.1.0 (10)` (`174fdddd-2c85-4739-bf1a-991220e27999`) reached `VALID` shortly
  after upload. It was added to FORM Internal by API (`IN_BETA_TESTING`) and has
  German **What to Test** notes.
- Installation on the physical phone has not been observed.

## Release on 2026-12-22, build 11

Released **0.1.0 (11)** to **Internal** from `main` at `6ea3757`. The forecast now
credits its source under the panel, "Wetterdaten: DWD (CC BY 4.0), bearbeitet", as
the CC BY 4.0 licence of the DWD data asks. The weather sheet names the Deutscher
Wetterdienst in full.

- Stargate serves `6ea3757` (`deploy/ship.sh web`), whose privacy page names Bright
  Sky and Tailscale Funnel. The app links the nico.so privacy policy.
- Build `0.1.0 (11)` (`7f9b1ca5-65ca-4356-98be-afd08a99cb39`) reached `VALID` shortly
  after upload. It was added to FORM Internal by API (`IN_BETA_TESTING`) and has
  German **What to Test** notes.
- Installation on the physical phone has not been observed.

## Release on 2026-12-23, build 12

Released **0.1.0 (12)** to **Internal** from `main` at `932ebe3`. Looks keep garments
at their real length and shape again: the app sends each piece's stored bounding box
so the server crops its source photo, and `kind` now names length and leg shape
("ankle-length faux-fur coat", "balloon pants"). Existing coats, jackets, dresses,
skirts and pants are classified again once on connect. Try-ons return one photo
instead of copying the garment board.

- Stargate serves `932ebe3` (`deploy/ship.sh api`), which carries the new try-on
  prompt, the crop and the length vocabulary for `kind`.
- Build `0.1.0 (12)` (`c452c852-f16b-4157-be14-5ce31550d40f`) reached `VALID` shortly
  after upload. It was added to FORM Internal by API (`IN_BETA_TESTING`) and has
  German **What to Test** notes.
- Installation on the physical phone has not been observed.

## Release on 2026-12-23, build 13

Released **0.1.0 (13)** to **Internal** from `main` at `798096c`. The app runs at most
five pipeline jobs at once, the server's per-account limit. Further pieces show
"Wartet" until they get a slot, resubmit when the server still reports every slot
busy, and are dropped when the account changed or the piece was deleted while
waiting. Before, adding many photos quickly marked pieces over the limit as failed.

- No backend change. Stargate keeps serving the same API.
- Build `0.1.0 (13)` (`8b353a61-1a43-4d3f-b628-2c32a9db02fa`) reached `VALID`, was added
  to Internal by API (`IN_BETA_TESTING`) and has German **What to Test** notes.
- Installation on the physical phone has not been observed.

## Release on 2026-12-27, build 14

Released **0.1.0 (14)** to **Internal** from `main` at `3f4f473` (#50). `kind` now names
unusual surfaces such as faux fur, so a black faux-fur puffer no longer renders as plain
nylon in looks. `kindVersion` 3 re-classifies existing coats, jackets, dresses, skirts and
pants once. A retryable failed detection shows "Dieser Schritt ist fehlgeschlagen" with a
retry instead of the manual form.

- Stargate serves `3f4f473.165907` (`deploy/ship.sh`), which carries the new kind rule and
  logs failed pipeline jobs.
- Build `0.1.0 (14)` (`336b4e57-1c2d-43db-9f8b-23f45ed166f0`) reached `VALID`, was added
  to Internal by API (`IN_BETA_TESTING`) and has German **What to Test** notes.
- Installation on the physical phone has not been observed.
