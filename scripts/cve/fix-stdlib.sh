#!/bin/bash
# Fix stdlib CVEs by updating the go directive.
# Usage: fix-stdlib.sh STATE_FILE GO_VERSION CVE_ID [CVE_ID...]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

STATE_FILE="${1:?Usage: fix-stdlib.sh STATE_FILE GO_VERSION CVE_ID [CVE_ID...]}"
GO_VERSION="${2:?Missing GO_VERSION}"
shift 2
CVE_IDS=("$@")
[[ ${#CVE_IDS[@]} -gt 0 ]] || { echo "ERROR: At least one CVE_ID required" >&2; exit 1; }

load_state "$STATE_FILE"

echo "--- Fixing stdlib: go $GO_VERSION for ${CVE_IDS[*]} ---"

OLD_GO=$(grep '^go ' go.mod | awk '{print $2}')

# Update go directive in all go.mod files
while IFS= read -r GOMOD; do
  MODDIR=$(dirname "$GOMOD")
  if [[ "$MODDIR" == "." ]]; then
    go mod edit -go="${GO_VERSION}"
    go mod tidy
  else
    go -C "$MODDIR" mod edit -go="${GO_VERSION}"
    go -C "$MODDIR" mod tidy
  fi
done < <(find_gomods)

clean_gomod

# Check if Shipyard build image has sufficient Go version
if [[ "$SHIPYARD_GO_VERSION" != "unknown" ]]; then
  SHIPYARD_GO=$(echo "$SHIPYARD_GO_VERSION" | grep -oP '[0-9]+\.[0-9]+\.[0-9]+' || echo "")
  if [[ -n "$SHIPYARD_GO" ]]; then
    # Compare: is SHIPYARD_GO >= GO_VERSION?
    SHIP_MAJOR=$(echo "$SHIPYARD_GO" | cut -d. -f1)
    SHIP_MINOR=$(echo "$SHIPYARD_GO" | cut -d. -f2)
    SHIP_PATCH=$(echo "$SHIPYARD_GO" | cut -d. -f3)
    REQ_MAJOR=$(echo "$GO_VERSION" | cut -d. -f1)
    REQ_MINOR=$(echo "$GO_VERSION" | cut -d. -f2)
    REQ_PATCH=$(echo "$GO_VERSION" | cut -d. -f3)

    if [[ "$SHIP_MAJOR" -lt "$REQ_MAJOR" ]] || \
       { [[ "$SHIP_MAJOR" -eq "$REQ_MAJOR" ]] && [[ "$SHIP_MINOR" -lt "$REQ_MINOR" ]]; } || \
       { [[ "$SHIP_MAJOR" -eq "$REQ_MAJOR" ]] && [[ "$SHIP_MINOR" -eq "$REQ_MINOR" ]] && [[ "$SHIP_PATCH" -lt "$REQ_PATCH" ]]; }; then
      echo "NOTE: Shipyard build image has Go $SHIPYARD_GO but go.mod now requires $GO_VERSION"
      echo "CI may fail until Shipyard is updated with a newer Go version."
    fi
  fi
fi

# Stage all changed go.mod/go.sum files
git diff --name-only | grep -E 'go\.(mod|sum)$' | xargs -r git add

FIXES=$(printf '%s, ' "${CVE_IDS[@]}")
FIXES="${FIXES%, }"
git commit -s -m "$(cat <<EOF
Bump Go to $GO_VERSION for stdlib CVEs

Updates Go requirement from $OLD_GO to $GO_VERSION to address
stdlib vulnerabilities.

Fixes: $FIXES
EOF
)"

echo "FIXED: stdlib go $GO_VERSION for ${CVE_IDS[*]}"
