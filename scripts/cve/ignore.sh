#!/bin/bash
# Add a CVE to the .grype.yaml ignore list and commit.
# Usage: ignore.sh STATE_FILE PACKAGE CVE_ID SEVERITY REASON
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

STATE_FILE="${1:?Usage: ignore.sh STATE_FILE PACKAGE CVE_ID SEVERITY REASON}"
PACKAGE="${2:?Missing PACKAGE}"
CVE_ID="${3:?Missing CVE_ID}"
SEVERITY="${4:?Missing SEVERITY}"
REASON="${5:?Missing REASON}"

load_state "$STATE_FILE"

echo "--- Ignoring: $CVE_ID ($PACKAGE) [$SEVERITY] ---"

insert_grype_ignore .grype.yaml "$CVE_ID" "$PACKAGE" "$REASON"

git add .grype.yaml

ABBREV=$(abbreviate_package "$PACKAGE")

git commit -s -m "$(cat <<EOF
Ignore $ABBREV CVEs incompatible with $BRANCH

$REASON
EOF
)"

echo "IGNORED: $CVE_ID ($PACKAGE) — $REASON"
