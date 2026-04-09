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
