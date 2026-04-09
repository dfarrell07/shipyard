#!/bin/bash
# Scan for CVEs using grype.
# Usage: scan.sh STATE_FILE [--fresh] [--json]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

STATE_FILE="${1:?Usage: scan.sh STATE_FILE [--fresh] [--json]}"
shift
load_state "$STATE_FILE"

# Collect flags for run_grype
GRYPE_FLAGS=()
for arg in "$@"; do
  case "$arg" in
    --fresh|--json) GRYPE_FLAGS+=("$arg") ;;
    *) echo "Unknown flag: $arg" >&2; exit 1 ;;
  esac
done

# Build if needed (e.g., submariner repo with UPX compression for stdlib CVE detection)
if [[ "$NEEDS_BUILD_FOR_SCAN" == "true" ]]; then
  if ! make BUILD_UPX=false build >&2; then
    echo "WARNING: Build failed. Scanning source only (may miss stdlib CVEs in binaries)." >&2
  fi
fi

# Clean build artifacts before scanning (output to stderr to keep stdout clean for --json)
rm -rf ./bin ./dist ./output
make clean >&2 2>&1 || true

run_grype "${GRYPE_FLAGS[@]}"
