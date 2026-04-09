#!/bin/bash
# Add a CVE to the .grype.yaml ignore list and commit.
# Usage: ignore.sh STATE_FILE PACKAGE CVE_ID SEVERITY REASON
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

STATE_FILE="${1:?Usage: ignore.sh STATE_FILE PACKAGE CVE_ID SEVERITY REASON}"
PACKAGE="${2:?Missing PACKAGE}"
CVE_ID="${3:?Missing CVE_ID}"
SEVERITY="${4:?Missing SEVERITY}"
REASON="${5:?Missing REASON}"

load_state "$STATE_FILE"

echo "--- Ignoring: $CVE_ID ($PACKAGE) [$SEVERITY] ---"

# Append to .grype.yaml ignore list
# Insert before the last line of the ignore block (before exclude: or end of file)
cat >> .grype.yaml <<EOF
  # $REASON
  - vulnerability: $CVE_ID
    package:
      name: $PACKAGE
EOF

git add .grype.yaml

ABBREV=$(abbreviate_package "$PACKAGE")

git commit -s -m "$(cat <<EOF
Ignore $ABBREV CVEs incompatible with $BRANCH

$REASON
EOF
)"

echo "IGNORED: $CVE_ID ($PACKAGE) — $REASON"
