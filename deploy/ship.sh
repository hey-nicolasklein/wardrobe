#!/usr/bin/env sh
# Rolls the production stack on stargate and stamps a fresh version.
#
# The stamp proves the release went live: the script waits until nginx serves
# it from /version.json. Building without FORM_VERSION bakes the literal "dev"
# every time, so a deploy can't be told apart from the previous one.
#
#   deploy/ship.sh          # web + api (default)
#   deploy/ship.sh api      # api, plus web for the version stamp
set -eu

cd "$(dirname "$0")/.."

services="${*:-web api}"
# web carries version.json, so it always rebuilds — otherwise the stamp check
# below would never see the new version.
case " $services " in
  *" web "*) ;;
  *) services="web $services" ;;
esac

FORM_VERSION="$(git rev-parse --short HEAD)$(git diff --quiet || printf -- -dirty).$(date -u +%H%M%S)"
export FORM_VERSION

printf 'Shipping [%s] as %s\n' "$services" "$FORM_VERSION"
# shellcheck disable=SC2086
docker compose --env-file .env.production -f compose.production.yaml up -d --build --remove-orphans $services

port="$(sed -n 's/^FORM_WEB_PORT=//p' .env.production)"
: "${port:=18081}"
n=0
while [ "$n" -lt 40 ]; do
  served="$(curl -fsS "http://127.0.0.1:$port/version.json" 2>/dev/null || true)"
  case "$served" in
    *"$FORM_VERSION"*)
      printf 'Live on https://stargate.stork-platy.ts.net:8443 — %s\n' "$served"
      exit 0
      ;;
  esac
  n=$((n + 1))
  sleep 1
done
printf 'version.json never reported %s (last saw: %s)\n' "$FORM_VERSION" "${served:-nothing}" >&2
exit 1
