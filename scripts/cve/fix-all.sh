#!/bin/bash
# End-to-end CVE fix: detect, scan, fix each CVE, agent review, summary.
# Usage: fix-all.sh [repo] [branch]
set -euo pipefail

ORIG_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Copy scripts to a temp directory so they survive branch checkouts.
# When fixing the same repo the scripts live in (e.g., shipyard itself),
# detect.sh --setup-branch checks out a different branch and the scripts
# at ORIG_SCRIPT_DIR vanish from disk.
SCRIPT_DIR=$(mktemp -d "/tmp/cve-scripts.XXXXXX")
cp "$ORIG_SCRIPT_DIR"/*.sh "$ORIG_SCRIPT_DIR"/*.md "$SCRIPT_DIR/" 2>/dev/null || true

# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

# Clean up on exit: revert uncommitted changes, remove state file and temp scripts
# shellcheck disable=SC2317,SC2329 # invoked via trap EXIT
cleanup() {
  git checkout -- . 2>/dev/null || true
  rm -f "${STATE_FILE:-}"
  rm -rf "${SCRIPT_DIR:-}"
}
trap cleanup EXIT

# --- Phase 1: Deterministic ---

banner "Phase 1: Detect and Scan"

# detect.sh prints state file path as last line
STATE_FILE=$("$SCRIPT_DIR/detect.sh" "$@" --setup-branch | tee /dev/stderr | tail -1)
# shellcheck source=/dev/null
source "$STATE_FILE"
cd "$REPO"

echo ""
echo "Cleaning build artifacts..."
make clean >&2 2>&1 || true

echo "Scanning for CVEs..."
SCAN_JSON=$("$SCRIPT_DIR/scan.sh" "$STATE_FILE" --fresh --json) || SCAN_JSON=""

MATCH_COUNT=$(printf '%s\n' "$SCAN_JSON" | jq '.matches | length' 2>/dev/null) || MATCH_COUNT=""
if [[ -z "$MATCH_COUNT" ]]; then
  echo "ERROR: Scan failed or produced invalid output." >&2
  echo "Check scanner availability (grype or docker/podman)." >&2
  exit 1
fi

if [[ "$MATCH_COUNT" -eq 0 ]]; then
  banner "No CVEs Found"
  echo "Branch $BRANCH is clean."
  if [[ -n "$FIX_BRANCH" ]]; then
    git checkout "$ORIGINAL_REF" 2>/dev/null || true
    git branch -D "$FIX_BRANCH" 2>/dev/null && echo "Deleted empty fix branch: $FIX_BRANCH" || true
  fi
  exit 0
fi

echo "Found $MATCH_COUNT CVE matches."

# Show summary table from JSON
printf '%s\n' "$SCAN_JSON" | jq -r '
  ["NAME","INSTALLED","FIXED-IN","VULNERABILITY","SEVERITY"],
  (.matches[] | [.artifact.name, .artifact.version, (.vulnerability.fix.versions[0] // ""), .vulnerability.id, .vulnerability.severity]) |
  @tsv' 2>/dev/null | column -t || true

# --- Parse CVEs, group by package, pick highest fix version ---
banner "Phase 1: Fix CVEs"

# Extract unique package+fixVersion+cveIDs groups from JSON
# jq outputs: PACKAGE TAB FIXED_IN TAB CVE_ID (one line per match)
CVE_LINES=$(printf '%s\n' "$SCAN_JSON" | jq -r '
  [.matches[] |
    select(.vulnerability.fix.versions != null and (.vulnerability.fix.versions | length) > 0) |
    {
      pkg: .artifact.name,
      fixedIn: .vulnerability.fix.versions[0],
      cve: .vulnerability.id,
      severity: .vulnerability.severity,
      type: (if .artifact.name == "stdlib" then "stdlib" else "package" end)
    }
  ] |
  group_by(.pkg) |
  map({
    pkg: .[0].pkg,
    type: .[0].type,
    fixedIn: (map(.fixedIn) | sort | last),
    cves: map(.cve),
    severity: .[0].severity
  }) |
  .[] |
  "\(.type)\t\(.pkg)\t\(.fixedIn)\t\(.cves | join(","))\t\(.severity)"
' 2>/dev/null || echo "")

if [[ -z "$CVE_LINES" ]]; then
  echo "WARNING: Could not parse CVE data from JSON. All matches may lack fix versions."
  echo "Proceeding to agent review."
  CVE_LINES=""
fi

# Track results
FIX_SUMMARY=""
FIXED_COUNT=0
REVIEW_COUNT=0

while IFS=$'\t' read -r TYPE PKG FIX_VER CVE_CSV _SEVERITY; do
  [[ -z "$PKG" ]] && continue

  # Split CVE_CSV into array
  IFS=',' read -ra CVES <<< "$CVE_CSV"

  if [[ "$TYPE" == "stdlib" ]]; then
    STDLIB_EXIT=0
    FIX_OUTPUT=$("$SCRIPT_DIR/fix-stdlib.sh" "$STATE_FILE" "$FIX_VER" "${CVES[@]}" 2>&1) || STDLIB_EXIT=$?
    printf '%s\n' "$FIX_OUTPUT"
    if [[ "$STDLIB_EXIT" -eq 0 ]]; then
      FIX_SUMMARY+="FIXED: stdlib go $FIX_VER for ${CVES[*]}"$'\n'
      FIXED_COUNT=$((FIXED_COUNT + 1))
    else
      FIX_SUMMARY+="NEEDS_REVIEW: stdlib — fix-stdlib.sh exited $STDLIB_EXIT"$'\n'
      REVIEW_COUNT=$((REVIEW_COUNT + 1))
    fi
  else
    EXIT_CODE=0
    FIX_OUTPUT=$("$SCRIPT_DIR/fix-package.sh" "$STATE_FILE" "$PKG" "$FIX_VER" "${CVES[@]}" 2>&1) || EXIT_CODE=$?
    printf '%s\n' "$FIX_OUTPUT"
    case $EXIT_CODE in
      0)
        FIX_SUMMARY+="FIXED: $PKG v$FIX_VER for ${CVES[*]}"$'\n'
        FIXED_COUNT=$((FIXED_COUNT + 1))
        ;;
      2|3)
        REASON=$(echo "$FIX_OUTPUT" | grep "^NEEDS_REVIEW:" || echo "NEEDS_REVIEW: $PKG — exit code $EXIT_CODE")
        FIX_SUMMARY+="$REASON"$'\n'
        REVIEW_COUNT=$((REVIEW_COUNT + 1))
        ;;
      *)
        FIX_SUMMARY+="ERROR: $PKG — fix-package.sh failed with exit code $EXIT_CODE"$'\n'
        REVIEW_COUNT=$((REVIEW_COUNT + 1))
        ;;
    esac
  fi
done <<< "$CVE_LINES"

# Run tests
banner "Phase 1: Verify"
echo "Running unit tests..."
make unit || echo "WARNING: make unit failed"

echo ""
echo "Final scan..."
"$SCRIPT_DIR/scan.sh" "$STATE_FILE" 2>/dev/null || true

# --- Phase 2: Agent Review ---

banner "Phase 2: Agent Review"
"$SCRIPT_DIR/review.sh" "$STATE_FILE" "$FIX_SUMMARY" || true

# --- Phase 3: Summary ---

banner "Summary"

# shellcheck source=/dev/null
source "$STATE_FILE"

echo "Fixed: $FIXED_COUNT packages"
echo "Needs review: $REVIEW_COUNT packages"
echo ""
echo "$FIX_SUMMARY"

COMMIT_COUNT=$(git --no-pager log "origin/$BRANCH"..HEAD --oneline 2>/dev/null | wc -l)
if [[ "$COMMIT_COUNT" -gt 0 ]]; then
  echo "Commits:"
  git --no-pager log "origin/$BRANCH"..HEAD --oneline

  # Generate PR command
  echo ""
  CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD)
  BASE_BRANCH=$(echo "$CURRENT_BRANCH" | sed 's/fix-\([0-9.]*\)-.*/release-\1/; s/fix-devel-.*/devel/')
  PLURAL=$([[ "$COMMIT_COUNT" -eq 1 ]] && echo "" || echo "s")
  FORK_REMOTE=$(git remote -v | awk '!/submariner-io/ && /\(push\)/ { print $1; exit }')
  FORK_USER=$(git remote get-url "${FORK_REMOTE}" 2>/dev/null | sed -E 's#.*github.com[:/]+([^/]+)/.*#\1#')

  echo "PR command:"
  echo "git push $FORK_REMOTE $CURRENT_BRANCH && \\"
  echo "gh pr create \\"
  echo "  --title \"Fix CVE${PLURAL} in ${BASE_BRANCH}\" \\"
  echo "  --body \"See commit message${PLURAL} for details.\" \\"
  echo "  --base \"${BASE_BRANCH}\" \\"
  echo "  --head \"${FORK_USER}:${CURRENT_BRANCH}\" \\"
  echo "  --assignee \"@me\""
fi

if [[ "$FETCH_FAILED" == "true" ]]; then
  echo ""
  echo "WARNING: git fetch failed earlier. Branch was created from cached remote state."
  echo "Run 'git fetch' and re-run if it fetches new commits."
fi

# Exit code based on results
if [[ "$REVIEW_COUNT" -gt 0 ]]; then
  exit 2
fi
exit 0
