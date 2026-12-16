<p align="center">
  <img src="apps/mobile/assets/brand/icon.svg" width="112" alt="FORM app icon">
</p>

<h1 align="center">FORM</h1>

<p align="center">
  Your wardrobe, clean and on your phone.<br>
  Photograph your clothes, get a tidy catalog, and build looks from what you already own.
</p>

<p align="center">
  <img src="docs/readme/wardrobe.jpg" width="250" alt="Wardrobe with catalog images">
  &nbsp;
  <img src="docs/readme/intake.jpg" width="250" alt="Adding pieces from one photo">
  &nbsp;
  <img src="docs/readme/looks.jpg" width="250" alt="Looks grouped by occasion">
</p>

## What it does

- **Wardrobe.** Every piece gets a clean catalog image, a name, a category and its colors. Owned, wishlist and archive live side by side and are searchable.
- **Intake.** One photo can hold several pieces. FORM detects them, proposes metadata and you confirm. Detection is free, a catalog image costs one credit per piece.
- **Looks.** Combinations of your own pieces, grouped by occasion and by piece. AI images are an optional extra. Nothing in the wardrobe depends on them.

The clean catalog is the core of the product. See [`apps/mobile/PRODUCT.md`](apps/mobile/PRODUCT.md) for the product direction and [`CONTEXT.md`](CONTEXT.md) for the domain language.

## Repository

| Path | What |
| --- | --- |
| `apps/mobile` | Flutter app for iOS, shipped via TestFlight. Bloc, go_router, easy_localization |
| `apps/api` | Hono API |
| `apps/worker` | Background worker for detection and image generation |
| `packages/service` | Domain logic, Postgres migrations, CLIs |
| `packages/contracts` | Shared API contracts |
| `deploy` | Ship, backup and restore scripts, nginx config, and the public privacy policy |

Accounts sign in with Apple, Google or email and password. Usage is metered in credits. Details in [`docs/accounts-and-billing.md`](docs/accounts-and-billing.md).

## Local development

Node.js 24, Docker, and `fvm` for Flutter.

```sh
npm ci
cp .env.services.example .env.services.local
cp apps/api/.env.example apps/api/.env.local
npm run services:up              # Postgres (:55432) and MinIO
npm run services:migrate
npm run dev:production           # api and worker together
npm run dev:seed                 # optional: a dev account with ready pieces
```

The mobile app runs against that API:

```sh
cd apps/mobile
fvm flutter pub get
cp .env.example .env.development.json   # set FORM_API_BASE_URL
fvm flutter run --flavor development --dart-define-from-file=.env.development.json
```

More in [`apps/mobile/README.md`](apps/mobile/README.md).

### Real wardrobe in the iOS simulator

Use a private Mac with Xcode, Python 3.9+, Docker, FVM and SSH access to
`stargate` for the first download. Open the target iPhone simulator and run
these commands from the repository root.

```sh
(cd apps/mobile && fvm flutter pub get)
xcrun simctl list devices booted
npm run seed:simulator                         # optional dry run, no simulator changes
npm run seed:simulator -- --device <UDID>      # use the simulator ID from the list
```

Open **FORM Seed** (`de.nicolasklein.form.dev.seed`). Each install replaces
only this disposable app's wardrobe database and media. The regular FORM
app stays installed. Repeat the last command to return to the snapshot.

The script caches the 20261215T145603Z pre-stateless dump, storage archive
and decoded objects in the ignored `.verify/backup/` directory. They contain
private photos and account data. Never share them or commit them. Temporary
Postgres and MinIO containers have no network access. The importer validates
the records using the Flutter models and builds a new Drift database with
the original media, preview keys, saved looks, collections and character sheets.
It imports no login sessions. Deleted records and unsaved proposals stay out.

The seed uses German and Berlin for the forecast. Change the city in
**Looks → Look erstellen**. Leave the local FORM API on port 4144 stopped
to try offline suggestions without signing in or spending credits.
Forecasts and city name search use Open-Meteo and require internet access.
Choose **Ohne Wetter** to skip both the forecast and seasonal matching for
this look while retaining your saved location.

For a one-time forecast, tap the location in **Look erstellen** and select
**Aktuellen Standort verwenden**. When permission is needed, **Nicht jetzt**
returns to manual search and **Weiter** opens the system prompt. Approximate
location is enough. FORM rounds the coordinates to two decimals for Open-Meteo,
keeps them in memory for this look and leaves your saved city unchanged.
If the simulator has no position, select a simulated location in Xcode.

Five-digit German postcodes work offline. The bundled index is adapted from
[GeoNames postal codes](https://www.geonames.org/) under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). It keeps unique
postcode and place pairs, German state names and coordinates. To update it,
download [DE.zip](https://download.geonames.org/export/zip/DE.zip) and run
`python3 scripts/build-postcodes.py /path/to/DE.zip`.

### Two databases

| Database | Used by | Safe to reset |
| --- | --- | --- |
| `form` | `npm run dev:*` via `apps/api/.env.local` | No, this is your dev wardrobe |
| `form_fixtures` | integration tests and `fixtures:reset` via `.env.services.local` | Yes |

`resetFixtures` truncates every table and refuses any database whose name does not end in `_fixtures`. A fresh checkout creates the fixture database once:

```sh
docker compose exec postgres createdb -U form form_fixtures
```

## Checks

```sh
npm run verify                   # unit and contract checks for all workspaces
npm run verify:mobile            # flutter analyze and flutter test
npm run test:integration         # against form_fixtures
```

[`AGENTS.md`](AGENTS.md) says which check fits which change.

## Releases

| Target | How | Docs |
| --- | --- | --- |
| Backend on stargate | `deploy/ship.sh` (all) or `deploy/ship.sh api worker` | [`docs/public-access.md`](docs/public-access.md) |
| iOS TestFlight | `npm run release:testflight -- --build-number N` | [`docs/testflight.md`](docs/testflight.md) |
| Production backups | nightly via cron on stargate, `deploy/backup-nightly.sh` | [`docs/backups.md`](docs/backups.md) |

`ship.sh` stamps `FORM_VERSION` and waits until `/version.json` reports it. Calling Compose directly bakes `dev` into the image, and the deploy can't be confirmed.
