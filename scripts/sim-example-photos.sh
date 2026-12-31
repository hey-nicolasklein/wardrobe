#!/usr/bin/env bash
# Example outfit photos for testing item extraction in an iOS Simulator.
#
#   scripts/sim-example-photos.sh push "<sim name>"  # .example-photos/ -> sim Photos
#
# The photos are personal data. They stay in the git-ignored .example-photos/
# directory and are put there by hand.
set -euo pipefail

cd "$(dirname "$0")/.."
dir=.example-photos

push() {
  local sim="${1:?Usage: $0 push \"<simulator name or UDID>\"}"
  local udid
  udid="$(xcrun simctl list devices -j | python3 -c '
import json, sys
want = sys.argv[1]
for devices in json.load(sys.stdin)["devices"].values():
    for d in devices:
        if want in (d["name"], d["udid"]):
            print(d["udid"]); sys.exit()
sys.exit(f"No simulator named {want!r}")' "$sim")"

  shopt -s nullglob
  local photos=("$dir"/*)
  if (( ${#photos[@]} == 0 )); then
    printf 'No photos in %s. Put some outfit photos there first.\n' "$dir" >&2
    exit 1
  fi
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl addmedia "$udid" "${photos[@]}"
  printf 'Pushed %d photos to %s (%s)\n' "${#photos[@]}" "$sim" "$udid"
}

case "${1:-}" in
  push) shift; push "$@" ;;
  *) printf 'Usage: %s push "<simulator name or UDID>"\n' "$0" >&2; exit 1 ;;
esac
