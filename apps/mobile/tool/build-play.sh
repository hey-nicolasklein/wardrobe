#!/usr/bin/env bash
# Builds the signed Android App Bundle for Google Play internal testing.
# Usage: bash tool/build-play.sh --build-number N [--version X.Y.Z] [--check-only]
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo 'Usage: bash tool/build-play.sh --build-number N [--version X.Y.Z] [--check-only]'
}

build_number=''
release_version=''
check_only=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --build-number|--version)
      if [[ $# -lt 2 ]]; then usage >&2; exit 2; fi
      if [[ "$1" == '--build-number' ]]; then build_number="$2"; else release_version="$2"; fi
      shift 2 ;;
    --check-only) check_only=true; shift ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

if [[ ! "$build_number" =~ ^[1-9][0-9]*$ ]]; then
  echo 'Choose a version code above every bundle already uploaded to Play.' >&2
  exit 2
fi
if [[ -z "$release_version" ]]; then
  release_version=$(sed -nE 's/^version:[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+)\+[0-9]+[[:space:]]*$/\1/p' pubspec.yaml)
fi
if [[ ! "$release_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo 'Version must be X.Y.Z.' >&2
  exit 2
fi

# Dart defines are embedded in the binary, including unused development secrets.
python3 - <<'PY'
import json
from pathlib import Path
from urllib.parse import urlparse

config = json.loads(Path('.env.production.json').read_text())
url = urlparse(config.get('FORM_API_BASE_URL', ''))
if url.scheme != 'https' or not url.hostname or url.username or url.password:
    raise SystemExit('Play builds require an HTTPS API URL without credentials.')
if config.get('DEV_MODE', False) not in (False, 'false'):
    raise SystemExit('Disable DEV_MODE before building for Play.')
if any(config.get(key) for key in ('DEV_EMAIL', 'DEV_PASSWORD')):
    raise SystemExit('Remove DEV_EMAIL and DEV_PASSWORD from the release config.')
if not config.get('GOOGLE_SERVER_CLIENT_ID', '').endswith('.apps.googleusercontent.com'):
    raise SystemExit('Android sign-in needs GOOGLE_SERVER_CLIENT_ID (the web OAuth client).')
print('Production configuration checked; no development credentials embedded.')
PY

# Without key.properties Gradle silently signs with the debug key, which Play rejects.
if [[ ! -f android/key.properties ]]; then
  echo 'Missing android/key.properties for the Play upload key.' >&2
  exit 1
fi
echo "Play release: ${release_version} (${build_number}), de.nicolasklein.form."
if [[ "$check_only" == true ]]; then exit 0; fi

bash tool/verify.sh
fvm flutter build appbundle \
  --flavor production \
  --dart-define-from-file=.env.production.json \
  "--build-name=$release_version" \
  "--build-number=$build_number"

bundle=build/app/outputs/bundle/productionRelease/app-production-release.aab
# Play only accepts bundles signed with the registered upload key.
prop() { sed -n "s/^$1=//p" android/key.properties; }
upload_sha1=$(keytool -list -v -keystore "android/$(prop storeFile)" -alias "$(prop keyAlias)" \
  -storepass "$(prop storePassword)" | sed -n 's/^[[:space:]]*SHA1: //p')
bundle_sha1=$(keytool -printcert -jarfile "$bundle" | sed -n 's/^[[:space:]]*SHA1: //p')
if [[ -z "$upload_sha1" || "$bundle_sha1" != "$upload_sha1" ]]; then
  echo 'Bundle is not signed with the Play upload key.' >&2
  exit 1
fi
echo "Built $bundle"
echo 'Upload it to the internal testing track in Play Console.'
