#!/bin/bash
# Find a Go package in go.mod files, check for replace directives and dependencies.
# Usage: locate.sh STATE_FILE PACKAGE
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

STATE_FILE="${1:?Usage: locate.sh STATE_FILE PACKAGE}"
PACKAGE="${2:?Usage: locate.sh STATE_FILE PACKAGE}"
load_state "$STATE_FILE"

echo "=== Locating: $PACKAGE ==="

# Find in go.mod files
FOUND_IN=""
if grep -q "$PACKAGE" go.mod 2>/dev/null; then
  FOUND_IN="go.mod"
fi
if [[ "$HAS_TOOLS_GOMOD" == "true" ]] && grep -q "$PACKAGE" tools/go.mod 2>/dev/null; then
  FOUND_IN="${FOUND_IN:+$FOUND_IN }tools/go.mod"
fi

if [[ -z "$FOUND_IN" ]]; then
  echo "ERROR: $PACKAGE not found in any go.mod" >&2
  exit 1
fi
echo "Found in: $FOUND_IN"

# Check for replace directives
PKG_BASENAME=$(basename "$PACKAGE")
REPLACE_HITS=$(grep "replace.*${PKG_BASENAME}" go.mod tools/go.mod 2>/dev/null || true)
if [[ -n "$REPLACE_HITS" ]]; then
  echo ""
  echo "REPLACE DIRECTIVES:"
  echo "$REPLACE_HITS"
fi

# Show dependency graph excerpt
echo ""
echo "Dependency graph:"
if echo "$FOUND_IN" | grep -q "go.mod"; then
  go mod graph 2>/dev/null | grep "$PACKAGE" | head -10 || true
fi
if echo "$FOUND_IN" | grep -q "tools/go.mod"; then
  echo "(tools)"
  go -C tools mod graph 2>/dev/null | grep "$PACKAGE" | head -10 || true
fi
