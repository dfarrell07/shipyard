#!/bin/bash
# Unit tests for CVE fix library functions.
# Runs without docker, grype, or network access.
# Uses the real shipyard repo for integration tests.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

PASS=0
FAIL=0

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc (expected: $expected, actual: $actual)"
    FAIL=$((FAIL + 1))
  fi
}

assert_file_contains() {
  local desc="$1" file="$2" pattern="$3"
  if grep -q "$pattern" "$file" 2>/dev/null; then
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc — pattern '$pattern' not in $file"
    FAIL=$((FAIL + 1))
  fi
}

assert_file_not_contains() {
  local desc="$1" file="$2" pattern="$3"
  if ! grep -q "$pattern" "$file" 2>/dev/null; then
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc — pattern '$pattern' found in $file"
    FAIL=$((FAIL + 1))
  fi
}

TMPDIR_TEST=$(mktemp -d)
trap 'rm -rf "$TMPDIR_TEST"' EXIT

# === state_file_path ===
echo "state_file_path"
assert_eq "basic" "/tmp/cve-fix-shipyard-release-0-23.env" \
  "$(state_file_path "/path/to/shipyard" "release-0.23")"
assert_eq "dots in branch" "/tmp/cve-fix-operator-release-0-23.env" \
  "$(state_file_path "/path/to/operator" "release-0.23")"
assert_eq "devel branch" "/tmp/cve-fix-admiral-devel.env" \
  "$(state_file_path "/path/to/admiral" "devel")"

# === abbreviate_package ===
echo "abbreviate_package"
assert_eq "github" "docker/docker" "$(abbreviate_package "github.com/docker/docker")"
assert_eq "golang.org/x" "x/net" "$(abbreviate_package "golang.org/x/net")"
assert_eq "helm" "helm/v3" "$(abbreviate_package "helm.sh/helm/v3")"
assert_eq "k8s.io kept" "k8s.io/client-go" "$(abbreviate_package "k8s.io/client-go")"
assert_eq "other kept" "go.etcd.io/bbolt" "$(abbreviate_package "go.etcd.io/bbolt")"
assert_eq "nested" "go-git/go-git/v5" "$(abbreviate_package "github.com/go-git/go-git/v5")"

# === clean_gomod ===
echo "clean_gomod"
cat > "$TMPDIR_TEST/go.mod" <<'GOMOD'
module test
go 1.25.0
toolchain go1.25.1

require (
	example.com/foo v1.0.0
)
GOMOD
(cd "$TMPDIR_TEST" && clean_gomod)
assert_file_not_contains "toolchain removed" "$TMPDIR_TEST/go.mod" "^toolchain"
assert_file_contains "go directive kept" "$TMPDIR_TEST/go.mod" "^go 1.25.0"

# === load_state ===
echo "load_state"
if load_state "/tmp/nonexistent-cve-test.env" 2>/dev/null; then
  echo "  FAIL: should fail for missing file"; FAIL=$((FAIL + 1))
else
  PASS=$((PASS + 1))
fi

STATE_TEST="$TMPDIR_TEST/test.env"
cat > "$STATE_TEST" <<EOF
REPO="$TMPDIR_TEST"
BRANCH="devel"
EOF
if (load_state "$STATE_TEST" && [[ "$BRANCH" == "devel" ]]); then
  PASS=$((PASS + 1))
else
  echo "  FAIL: load_state didn't source variables"; FAIL=$((FAIL + 1))
fi

# === insert_grype_ignore ===
echo "insert_grype_ignore"

# With exclude: section — entry must go before it
cp "$REPO_ROOT/.grype.yaml" "$TMPDIR_TEST/with-exclude.yaml"
insert_grype_ignore "$TMPDIR_TEST/with-exclude.yaml" "GHSA-test-1234" "example.com/pkg" "Test reason"
IGNORE_LINE=$(grep -n "GHSA-test-1234" "$TMPDIR_TEST/with-exclude.yaml" | head -1 | cut -d: -f1)
EXCLUDE_LINE=$(grep -n "^exclude:" "$TMPDIR_TEST/with-exclude.yaml" | head -1 | cut -d: -f1)
if [[ -n "$IGNORE_LINE" ]] && [[ -n "$EXCLUDE_LINE" ]] && [[ "$IGNORE_LINE" -lt "$EXCLUDE_LINE" ]]; then
  PASS=$((PASS + 1))
else
  echo "  FAIL: entry not before exclude ($IGNORE_LINE vs $EXCLUDE_LINE)"; FAIL=$((FAIL + 1))
fi
assert_file_contains "entry present" "$TMPDIR_TEST/with-exclude.yaml" "GHSA-test-1234"
assert_file_contains "original preserved" "$TMPDIR_TEST/with-exclude.yaml" "CVE-2015-5237"
assert_file_contains "exclude preserved" "$TMPDIR_TEST/with-exclude.yaml" "ovn-kubernetes"

# Without exclude: section — append
cat > "$TMPDIR_TEST/no-exclude.yaml" <<'YAML'
---
ignore:
  - vulnerability: CVE-2015-5237
    package:
      name: google.golang.org/protobuf
YAML
insert_grype_ignore "$TMPDIR_TEST/no-exclude.yaml" "GHSA-aaaa-bbbb" "example.com/other" "No exclude"
assert_file_contains "appended" "$TMPDIR_TEST/no-exclude.yaml" "GHSA-aaaa-bbbb"

# === detect.sh (real repo) ===
echo "detect.sh"
DETECT_OUT=$("$SCRIPT_DIR/detect.sh" "$REPO_ROOT" devel 2>&1) || true
assert_eq "detects branch" "true" \
  "$(echo "$DETECT_OUT" | grep -q "Branch: devel" && echo "true" || echo "false")"
DETECT_STATE=$(echo "$DETECT_OUT" | tail -1)
if [[ -f "$DETECT_STATE" ]]; then
  PASS=$((PASS + 1)); rm -f "$DETECT_STATE"
else
  echo "  FAIL: state file not created"; FAIL=$((FAIL + 1))
fi

# Short version normalization
DETECT_OUT=$("$SCRIPT_DIR/detect.sh" "$REPO_ROOT" 0.23 2>&1) || true
assert_eq "normalizes 0.23" "true" \
  "$(echo "$DETECT_OUT" | grep -q "release-0.23" && echo "true" || echo "false")"
rm -f "$(echo "$DETECT_OUT" | tail -1)" 2>/dev/null

# Error cases
if "$SCRIPT_DIR/detect.sh" /nonexistent devel 2>/dev/null; then
  echo "  FAIL: should fail for nonexistent repo"; FAIL=$((FAIL + 1))
else
  PASS=$((PASS + 1))
fi
if "$SCRIPT_DIR/detect.sh" /tmp devel 2>/dev/null; then
  echo "  FAIL: should fail for non-git dir"; FAIL=$((FAIL + 1))
else
  PASS=$((PASS + 1))
fi

# === locate.sh (real repo) ===
echo "locate.sh"
DETECT_OUT=$("$SCRIPT_DIR/detect.sh" "$REPO_ROOT" devel 2>&1) || true
LOCATE_STATE=$(echo "$DETECT_OUT" | tail -1)

LOCATE_OUT=$(bash "$SCRIPT_DIR/locate.sh" "$LOCATE_STATE" "k8s.io/client-go" 2>&1) || true
assert_eq "finds in go.mod" "true" \
  "$(echo "$LOCATE_OUT" | grep -q "Found in:" && echo "true" || echo "false")"

LOCATE_OUT=$(bash "$SCRIPT_DIR/locate.sh" "$LOCATE_STATE" "github.com/golangci/golangci-lint" 2>&1) || true
assert_eq "finds in tools" "true" \
  "$(echo "$LOCATE_OUT" | grep -q "Found in:.*tools" && echo "true" || echo "false")"

if bash "$SCRIPT_DIR/locate.sh" "$LOCATE_STATE" "nonexistent/package" >/dev/null 2>&1; then
  echo "  FAIL: should fail for missing package"; FAIL=$((FAIL + 1))
else
  PASS=$((PASS + 1))
fi
rm -f "$LOCATE_STATE"

# === CVE ID formatting ===
echo "CVE ID formatting"
CVE_IDS=("GHSA-aaaa-bbbb-cccc" "GHSA-dddd-eeee-ffff")
FIXES=$(printf '%s, ' "${CVE_IDS[@]}"); FIXES="${FIXES%, }"
assert_eq "multi join" "GHSA-aaaa-bbbb-cccc, GHSA-dddd-eeee-ffff" "$FIXES"

CVE_IDS=("GHSA-1111-2222-3333")
FIXES=$(printf '%s, ' "${CVE_IDS[@]}"); FIXES="${FIXES%, }"
assert_eq "single join" "GHSA-1111-2222-3333" "$FIXES"

# === Summary ===
echo ""
TOTAL=$((PASS + FAIL))
echo "$PASS/$TOTAL passed"
if [[ "$FAIL" -gt 0 ]]; then echo "$FAIL FAILED"; exit 1; fi
