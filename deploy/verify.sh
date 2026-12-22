#!/usr/bin/env bash
set -euo pipefail

if [[ ! -f .env.production ]]; then
  printf 'Missing .env.production. Verification must run from the deployment checkout.\n' >&2
  exit 1
fi

set -a
# shellcheck disable=SC1091
source .env.production
set +a

compose=(docker compose --env-file .env.production -f compose.production.yaml)
verify_origin="${FORM_VERIFY_ORIGIN:-${PUBLIC_WEB_ORIGIN:?PUBLIC_WEB_ORIGIN must be set}}"
curl_args=(--fail --silent --show-error)
if [[ -n "${FORM_VERIFY_RESOLVE:-}" ]]; then
  curl_args+=(--resolve "$FORM_VERIFY_RESOLVE")
fi
"${compose[@]}" up -d --wait
"${compose[@]}" ps --status running --services | sort > "${TMPDIR:-/tmp}/form-running-services"

expected_services=$'api\npostgres\nweb'
if [[ "$(<"${TMPDIR:-/tmp}/form-running-services")" != "$expected_services" ]]; then
  printf 'Not every production service is running.\n' >&2
  "${compose[@]}" ps >&2
  exit 1
fi

curl "${curl_args[@]}" "$verify_origin/health/ready" \
  | grep --quiet '"status":"ready"'
curl "${curl_args[@]}" "$verify_origin/v1/meta" \
  | grep --quiet '"contractVersion":6'
curl "${curl_args[@]}" --head "$verify_origin" >/dev/null

active_account_count="$("${compose[@]}" exec -T postgres psql \
  --dbname="${POSTGRES_DB:-form}" --username="${POSTGRES_USER:-form}" \
  --tuples-only --no-align --command='SELECT count(*) FROM accounts WHERE disabled_at IS NULL')"
if (( active_account_count < 1 )); then
  printf 'Production verification requires at least one active account.\n' >&2
  exit 1
fi

printf 'Production stateless deployment is ready at %s with %s active account(s).\n' \
  "$verify_origin" "$active_account_count"
