# Google Play internal testing

Play Console app: **FORM: Outfit & Kleiderschrank**, package `de.nicolasklein.form`,
developer account `heynicolasklein` (private account, ID `6364918841836129392`,
app ID `4972659869734324923`). Only the internal testing track is in use. Testers
come from the email list **FORM Internal** (up to 100 people, no Google review).
Until the store listing is complete, testers see the temporary name
`de.nicolasklein.form (unreviewed)`.

Production for everyone needs a closed test with at least 12 testers for 14 days
first. That is a separate decision.

## Signing

Play App Signing is on. Google holds the app signing key; we sign with the upload key.

| Key | Where | SHA-1 |
| --- | --- | --- |
| Upload key | `.secrets/form-upload.jks`, alias `upload` | `D9:32:19:27:1E:BD:C1:AD:DD:73:48:F4:45:40:76:77:49:FB:92:C5` |
| App signing key (classic, in use) | Google (Play Console → App-Signatur) | `AB:31:A0:9D:02:71:50:4A:FB:EE:22:37:B3:2E:A5:12:1F:3F:F6:3C` |
| App signing key (post-quantum) | Google | `5E:1F:46:EE:E8:91:15:04:93:B8:C0:75:2B:38:88:7A:F4:07:40:8D` |
| Previous app signing key (2026-11-03) | Google | `89:E2:F5:BA:36:28:27:24:14:65:2F:7B:62:6C:05:68:2D:CF:8C:7D` |

`apps/mobile/android/key.properties` (ignored) points Gradle at the upload key.
Without it, release builds fall back to the debug key and Play rejects them.

## Google sign-in

Android has no Apple sign-in, so Google is the only sign-in there. GCP project
`form-app-510711` ("Form App") holds the OAuth clients:

- Web "FORM Server" `746638282371-n6jonn2k3f95b941e30354vi604jgga4.apps.googleusercontent.com`.
  The app sends it as `GOOGLE_SERVER_CLIENT_ID`, and Android ID tokens carry it as
  their audience, so the API needs it in `GOOGLE_CLIENT_IDS`.
- Android "FORM Android (upload key)" for locally signed release builds.
- Android "FORM Android (Play signing)", "(Play signing, previous)" and
  "(Play signing, post-quantum)", one per Play app signing key above. Installs
  from Play carry Google's signature, so Google sign-in needs these.

The consent screen is published ("In Produktion", external). It only asks for
email and profile, so it needs no Google review and any Google account can sign in.
Homepage and privacy link point at `https://stargate.stork-platy.ts.net:8443/`.

stargate's `.env.production` sets `GOOGLE_CLIENT_IDS` to the web client ID. Add the
iOS client ID there too once iOS gets Google sign-in. The API reads it at start, so
a change needs the `api` container recreated.

## Release flow

1. Pick a version code above every bundle in Play (App bundle explorer).
2. From the repo root:

   ```sh
   npm run build:play -- --build-number N --check-only
   npm run build:play -- --build-number N
   ```

   The script checks the production config, runs `verify.sh`, builds
   `apps/mobile/build/app/outputs/bundle/productionRelease/app-production-release.aab`
   and confirms it is signed with the upload key.
3. Play Console → Testen und veröffentlichen → Interner Test → Neuen Release
   erstellen. Upload the AAB, add German release notes, then Speichern und
   veröffentlichen.
4. Testers join through the link under Interner Test → Tester → "Link kopieren",
   with the Google account that is on the FORM Internal list.

Building needs the Android `cmdline-tools` in `~/Library/Android/sdk`, otherwise
Flutter fails to strip native debug symbols.

## Releases

| Date | Version | Code | Notes |
| --- | --- | --- | --- |
| 2026-12-23 | 0.1.0 | 6 | First internal test. Available to FORM Internal. |
| 2026-12-23 | 0.1.0 | 7 | Rebuilt from main for API contract 6. Published to FORM Internal. |
| 2026-12-23 | 0.1.0 | 8 | Five-job limit and "Wartet" state, from main at `798096c`. Published to FORM Internal. |
