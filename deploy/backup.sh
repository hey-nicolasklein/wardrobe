#!/usr/bin/env bash
set -euo pipefail

if [[ ! -f .env.production ]]; then
  printf 'Missing .env.production. Copy .env.production.example and fill in the deployment values.\n' >&2
  exit 1
fi

set -a
# shellcheck disable=SC1091
source .env.production
set +a

backup_dir="${1:?Usage: ./deploy/backup.sh /path/to/backup-dir}"
timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$backup_dir/$timestamp"

docker compose --env-file .env.production -f compose.production.yaml exec -T postgres \
  pg_dump --format=custom --no-owner --clean --if-exists \
  --dbname="${POSTGRES_DB:-form}" --username="${POSTGRES_USER:-form}" \
  > "$backup_dir/$timestamp/postgres.dump"

# Archive historical object-storage if still present on disk.
if [[ -n "${FORM_DATA_DIR:-}" && -d "${FORM_DATA_DIR}/object-storage" ]]; then
  tar --xattrs --acls --numeric-owner -C "${FORM_DATA_DIR}" \
    -czf "$backup_dir/$timestamp/object-storage.tar.gz" object-storage
fi

printf 'Created backup at %s\n' "$backup_dir/$timestamp"
