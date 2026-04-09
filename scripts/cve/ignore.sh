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

# Insert into .grype.yaml ignore list (before exclude: section, not at end of file)
if grep -qn '^exclude:' .grype.yaml 2>/dev/null; then
  EXCLUDE_LINE=$(grep -n '^exclude:' .grype.yaml | head -1 | cut -d: -f1)
  {
    head -n "$((EXCLUDE_LINE - 1))" .grype.yaml
    cat <<ENTRY
  # $REASON
  - vulnerability: $CVE_ID
    package:
      name: $PACKAGE
ENTRY
    tail -n +"$EXCLUDE_LINE" .grype.yaml
  } > .grype.yaml.tmp
  mv .grype.yaml.tmp .grype.yaml
else
  cat >> .grype.yaml <<ENTRY
  # $REASON
  - vulnerability: $CVE_ID
    package:
      name: $PACKAGE
ENTRY
fi

git add .grype.yaml

ABBREV=$(abbreviate_package "$PACKAGE")

git commit -s -m "$(cat <<EOF
Ignore $ABBREV CVEs incompatible with $BRANCH

$REASON
EOF
)"

echo "IGNORED: $CVE_ID ($PACKAGE) — $REASON"
