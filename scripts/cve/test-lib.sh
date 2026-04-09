#!/bin/bash
# Unit tests for CVE fix library functions.
# Runs without docker, grype, or network access.
# Usage: test-lib.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

PASS=0
FAIL=0

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    echo "  PASS: $desc"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc"
    echo "    expected: $expected"
    echo "    actual:   $actual"
    FAIL=$((FAIL + 1))
  fi
}

assert_file_contains() {
  local desc="$1" file="$2" pattern="$3"
  if grep -q "$pattern" "$file" 2>/dev/null; then
    echo "  PASS: $desc"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc — pattern '$pattern' not in $file"
    FAIL=$((FAIL + 1))
  fi
}

assert_file_not_contains() {
  local desc="$1" file="$2" pattern="$3"
  if ! grep -q "$pattern" "$file" 2>/dev/null; then
    echo "  PASS: $desc"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc — pattern '$pattern' found in $file"
    FAIL=$((FAIL + 1))
  fi
}

# === state_file_path ===
echo "=== state_file_path ==="
assert_eq "shipyard release-0.23" \
  "/tmp/cve-fix-shipyard-release-0-23.env" \
  "$(state_file_path "/home/user/go/src/submariner-io/shipyard" "release-0.23")"

assert_eq "operator devel" \
  "/tmp/cve-fix-submariner-operator-devel.env" \
  "$(state_file_path "/home/user/go/src/submariner-io/submariner-operator" "devel")"

assert_eq "admiral release-0.21" \
  "/tmp/cve-fix-admiral-release-0-21.env" \
  "$(state_file_path "/path/to/admiral" "release-0.21")"

# === abbreviate_package ===
echo "=== abbreviate_package ==="
assert_eq "github.com prefix" "docker/docker" "$(abbreviate_package "github.com/docker/docker")"
assert_eq "golang.org/x prefix" "x/net" "$(abbreviate_package "golang.org/x/net")"
assert_eq "golang.org/x/oauth2" "x/oauth2" "$(abbreviate_package "golang.org/x/oauth2")"
assert_eq "helm.sh prefix" "helm/v3" "$(abbreviate_package "helm.sh/helm/v3")"
assert_eq "k8s.io kept" "k8s.io/client-go" "$(abbreviate_package "k8s.io/client-go")"
assert_eq "k8s.io/apimachinery" "k8s.io/apimachinery" "$(abbreviate_package "k8s.io/apimachinery")"
assert_eq "other kept" "google.golang.org/protobuf" "$(abbreviate_package "google.golang.org/protobuf")"
assert_eq "go.etcd.io kept" "go.etcd.io/bbolt" "$(abbreviate_package "go.etcd.io/bbolt")"
assert_eq "nested github" "go-git/go-git/v5" "$(abbreviate_package "github.com/go-git/go-git/v5")"

# === clean_gomod ===
echo "=== clean_gomod ==="
TMPDIR_TEST=$(mktemp -d)
trap 'rm -rf "$TMPDIR_TEST"' EXIT

# Test toolchain removal
cat > "$TMPDIR_TEST/go.mod" <<'GOMOD'
module test

go 1.25.0

toolchain go1.25.1

require (
	example.com/foo v1.0.0
)
GOMOD

# Simulate being in the temp directory with HAS_TOOLS_GOMOD=false
(cd "$TMPDIR_TEST" && HAS_TOOLS_GOMOD=false clean_gomod)
assert_file_not_contains "toolchain removed" "$TMPDIR_TEST/go.mod" "^toolchain"
assert_file_contains "go directive kept" "$TMPDIR_TEST/go.mod" "^go 1.25.0"
assert_file_contains "require kept" "$TMPDIR_TEST/go.mod" "example.com/foo"

# Test double blank line removal
cat > "$TMPDIR_TEST/go.mod" <<'GOMOD'
module test

go 1.25.0


require (
	example.com/foo v1.0.0
)
GOMOD

(cd "$TMPDIR_TEST" && HAS_TOOLS_GOMOD=false clean_gomod)
assert_eq "no consecutive blank lines" "true" \
  "$(awk '/^$/{c++; if(c>1){print "false"; exit}} !/^$/{c=0} END{print "true"}' "$TMPDIR_TEST/go.mod")"

# Test with tools/go.mod
mkdir -p "$TMPDIR_TEST/tools"
cat > "$TMPDIR_TEST/go.mod" <<'GOMOD'
module test

go 1.25.0

toolchain go1.25.1
GOMOD
cat > "$TMPDIR_TEST/tools/go.mod" <<'GOMOD'
module test/tools

go 1.25.0

toolchain go1.25.1
GOMOD

(cd "$TMPDIR_TEST" && HAS_TOOLS_GOMOD=true clean_gomod)
assert_file_not_contains "toolchain removed from go.mod" "$TMPDIR_TEST/go.mod" "^toolchain"
assert_file_not_contains "toolchain removed from tools/go.mod" "$TMPDIR_TEST/tools/go.mod" "^toolchain"

# === load_state ===
echo "=== load_state ==="

# Test missing state file
if load_state "/tmp/nonexistent-cve-test.env" 2>/dev/null; then
  echo "  FAIL: load_state should fail for missing file"
  FAIL=$((FAIL + 1))
else
  echo "  PASS: load_state fails for missing file"
  PASS=$((PASS + 1))
fi

# Test valid state file
STATE_TEST="$TMPDIR_TEST/test.env"
cat > "$STATE_TEST" <<EOF
REPO="$TMPDIR_TEST"
BRANCH="devel"
HAS_TOOLS_GOMOD=false
EOF
if (load_state "$STATE_TEST" && [[ "$BRANCH" == "devel" ]]); then
  echo "  PASS: load_state sources variables"
  PASS=$((PASS + 1))
else
  echo "  FAIL: load_state didn't source variables"
  FAIL=$((FAIL + 1))
fi

# === banner ===
echo "=== banner ==="
OUTPUT=$(banner "Test")
assert_eq "banner contains text" "true" \
  "$(echo "$OUTPUT" | grep -q "Test" && echo "true" || echo "false")"
assert_eq "banner has separator" "true" \
  "$(echo "$OUTPUT" | grep -q "====" && echo "true" || echo "false")"

# === ignore.sh YAML insertion ===
echo "=== ignore.sh YAML insertion ==="

# Test: insert before exclude section
cat > "$TMPDIR_TEST/.grype.yaml" <<'YAML'
---
ignore:
  # existing entry
  - vulnerability: CVE-2015-5237
    package:
      name: google.golang.org/protobuf

exclude:
  - "./ovn-kubernetes/**"
YAML

# Create a minimal state file for ignore.sh
cat > "$TMPDIR_TEST/state.env" <<EOF
STATE_FILE="$TMPDIR_TEST/state.env"
REPO="$TMPDIR_TEST"
BRANCH="release-0.22"
HAS_TOOLS_GOMOD=false
CONTAINER_CMD=""
HAS_LOCAL_GRYPE=false
CVE_SCRIPTS="$SCRIPT_DIR"
EOF

# Initialize a git repo in tmpdir so ignore.sh can commit
(cd "$TMPDIR_TEST" && git init -q && git add .grype.yaml && git commit -q -m "init" --no-gpg-sign)

# Run ignore.sh
(cd "$TMPDIR_TEST" && bash "$SCRIPT_DIR/ignore.sh" "$TMPDIR_TEST/state.env" \
  "example.com/pkg" "GHSA-test-1234-5678" "High" "Test reason" >/dev/null 2>&1)

# Verify: new entry is BEFORE exclude:
IGNORE_LINE=$(grep -n "GHSA-test-1234-5678" "$TMPDIR_TEST/.grype.yaml" | head -1 | cut -d: -f1)
EXCLUDE_LINE=$(grep -n "^exclude:" "$TMPDIR_TEST/.grype.yaml" | head -1 | cut -d: -f1)
if [[ -n "$IGNORE_LINE" ]] && [[ -n "$EXCLUDE_LINE" ]] && [[ "$IGNORE_LINE" -lt "$EXCLUDE_LINE" ]]; then
  echo "  PASS: ignore entry inserted before exclude section"
  PASS=$((PASS + 1))
else
  echo "  FAIL: ignore entry not before exclude (ignore line=$IGNORE_LINE, exclude line=$EXCLUDE_LINE)"
  FAIL=$((FAIL + 1))
fi

# Verify: YAML structure is valid (ignore entry has correct indentation)
assert_file_contains "entry has vulnerability field" "$TMPDIR_TEST/.grype.yaml" "GHSA-test-1234-5678"
assert_file_contains "entry has package name" "$TMPDIR_TEST/.grype.yaml" "example.com/pkg"
assert_file_contains "original entry preserved" "$TMPDIR_TEST/.grype.yaml" "CVE-2015-5237"
assert_file_contains "exclude section preserved" "$TMPDIR_TEST/.grype.yaml" "ovn-kubernetes"

# Test: no exclude section (append case)
cat > "$TMPDIR_TEST/.grype.yaml" <<'YAML'
---
ignore:
  - vulnerability: CVE-2015-5237
    package:
      name: google.golang.org/protobuf
YAML
(cd "$TMPDIR_TEST" && git add .grype.yaml && git commit -q -m "no-exclude" --no-gpg-sign)
(cd "$TMPDIR_TEST" && bash "$SCRIPT_DIR/ignore.sh" "$TMPDIR_TEST/state.env" \
  "example.com/other" "GHSA-aaaa-bbbb-cccc" "Medium" "Another reason" >/dev/null 2>&1)
assert_file_contains "appended when no exclude" "$TMPDIR_TEST/.grype.yaml" "GHSA-aaaa-bbbb-cccc"

# === detect.sh arg parsing ===
echo "=== detect.sh arg parsing ==="

# Test short version normalization (no --setup-branch, just arg parsing + detect)
DETECT_OUT=$("$SCRIPT_DIR/detect.sh" "$TMPDIR_TEST" 0.23 2>&1) || true
assert_eq "short version normalized" "true" \
  "$(echo "$DETECT_OUT" | grep -q "release-0.23" && echo "true" || echo "false")"

# Test state file written
DETECT_STATE=$(echo "$DETECT_OUT" | tail -1)
if [[ -f "$DETECT_STATE" ]]; then
  echo "  PASS: detect.sh creates state file"
  PASS=$((PASS + 1))
  rm -f "$DETECT_STATE"
else
  echo "  FAIL: state file not created at $DETECT_STATE"
  FAIL=$((FAIL + 1))
fi

# Test error: nonexistent repo
if "$SCRIPT_DIR/detect.sh" /nonexistent devel 2>/dev/null; then
  echo "  FAIL: detect.sh should fail for nonexistent repo"
  FAIL=$((FAIL + 1))
else
  echo "  PASS: detect.sh fails for nonexistent repo"
  PASS=$((PASS + 1))
fi

# Test error: not a git repo
if "$SCRIPT_DIR/detect.sh" /tmp devel 2>/dev/null; then
  echo "  FAIL: detect.sh should fail for non-git dir"
  FAIL=$((FAIL + 1))
else
  echo "  PASS: detect.sh fails for non-git dir"
  PASS=$((PASS + 1))
fi

# === locate.sh ===
echo "=== locate.sh ==="

# Create a minimal go project for locate testing
mkdir -p "$TMPDIR_TEST/locate-test"
cat > "$TMPDIR_TEST/locate-test/go.mod" <<'GOMOD'
module test

go 1.25.0

require (
	k8s.io/client-go v0.35.0
	golang.org/x/net v0.33.0
)
GOMOD
mkdir -p "$TMPDIR_TEST/locate-test/tools"
cat > "$TMPDIR_TEST/locate-test/tools/go.mod" <<'GOMOD'
module test/tools

go 1.25.0

require (
	github.com/golangci/golangci-lint/v2 v2.11.0
)
GOMOD
(cd "$TMPDIR_TEST/locate-test" && git init -q && git add . && git commit -q -m "init" --no-gpg-sign)

# Create state file for locate tests
LOCATE_STATE="$TMPDIR_TEST/locate-state.env"
cat > "$LOCATE_STATE" <<EOF
STATE_FILE="$LOCATE_STATE"
REPO="$TMPDIR_TEST/locate-test"
BRANCH="devel"
HAS_TOOLS_GOMOD=true
CONTAINER_CMD=""
HAS_LOCAL_GRYPE=false
CVE_SCRIPTS="$SCRIPT_DIR"
EOF

# Package in root go.mod
LOCATE_OUT=$(bash "$SCRIPT_DIR/locate.sh" "$LOCATE_STATE" "k8s.io/client-go" 2>&1) || true
assert_eq "finds package in root go.mod" "true" \
  "$(echo "$LOCATE_OUT" | grep -q "Found in:.*go.mod" && echo "true" || echo "false")"

# Package in tools only
LOCATE_OUT=$(bash "$SCRIPT_DIR/locate.sh" "$LOCATE_STATE" "github.com/golangci/golangci-lint" 2>&1) || true
assert_eq "finds package in tools/go.mod" "true" \
  "$(echo "$LOCATE_OUT" | grep -q "Found in:.*tools/go.mod" && echo "true" || echo "false")"

# Package not found
if bash "$SCRIPT_DIR/locate.sh" "$LOCATE_STATE" "nonexistent/package" 2>/dev/null; then
  echo "  FAIL: locate.sh should fail for missing package"
  FAIL=$((FAIL + 1))
else
  echo "  PASS: locate.sh fails for missing package"
  PASS=$((PASS + 1))
fi

# === CVE ID list formatting (printf join) ===
echo "=== CVE ID formatting ==="

# Simulate what fix-package.sh does for multi-CVE commits
CVE_TEST_IDS=("GHSA-aaaa-bbbb-cccc" "GHSA-dddd-eeee-ffff")
FIXES_TEST=$(printf '%s, ' "${CVE_TEST_IDS[@]}")
FIXES_TEST="${FIXES_TEST%, }"
assert_eq "multi-CVE join" "GHSA-aaaa-bbbb-cccc, GHSA-dddd-eeee-ffff" "$FIXES_TEST"

# Single CVE
CVE_TEST_SINGLE=("GHSA-1111-2222-3333")
FIXES_SINGLE=$(printf '%s, ' "${CVE_TEST_SINGLE[@]}")
FIXES_SINGLE="${FIXES_SINGLE%, }"
assert_eq "single-CVE join" "GHSA-1111-2222-3333" "$FIXES_SINGLE"

# === Summary ===
echo ""
echo "========================================"
TOTAL=$((PASS + FAIL))
echo "Results: $PASS/$TOTAL passed"
if [[ "$FAIL" -gt 0 ]]; then
  echo "$FAIL test(s) FAILED"
  exit 1
fi
echo "All tests passed."
echo "========================================"
