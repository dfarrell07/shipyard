#!/bin/bash
# Unit tests for CVE fix library functions.
# Runs without docker, grype, or network access.
# Uses the real shipyard repo for integration tests.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

PASS=0 FAIL=0
check() {
  local desc="$1"; shift
  local negate=false
  [[ "$1" == "!" ]] && { negate=true; shift; }
  local rc=0; "$@" 2>/dev/null || rc=$?
  if { [[ "$negate" == false ]] && [[ $rc -eq 0 ]]; } || \
     { [[ "$negate" == true ]] && [[ $rc -ne 0 ]]; }; then
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc"; FAIL=$((FAIL + 1))
  fi
}

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# === Pure functions ===
echo "pure functions"
check "state_file_path" test "$(state_file_path /x/shipyard release-0.23)" = "/tmp/cve-fix-shipyard-release-0-23.env"
check "state_file_path devel" test "$(state_file_path /x/admiral devel)" = "/tmp/cve-fix-admiral-devel.env"
check "abbrev github" test "$(abbreviate_package github.com/docker/docker)" = "docker/docker"
check "abbrev x/" test "$(abbreviate_package golang.org/x/net)" = "x/net"
check "abbrev helm" test "$(abbreviate_package helm.sh/helm/v3)" = "helm/v3"
check "abbrev k8s" test "$(abbreviate_package k8s.io/client-go)" = "k8s.io/client-go"
check "abbrev other" test "$(abbreviate_package go.etcd.io/bbolt)" = "go.etcd.io/bbolt"
check "abbrev nested" test "$(abbreviate_package github.com/go-git/go-git/v5)" = "go-git/go-git/v5"
IDS=("GHSA-aaaa" "GHSA-bbbb"); F=$(printf '%s, ' "${IDS[@]}"); F="${F%, }"
check "CVE join" test "$F" = "GHSA-aaaa, GHSA-bbbb"

# === clean_gomod ===
echo "clean_gomod"
printf 'module t\ngo 1.25.0\ntoolchain go1.25.1\n' > "$T/go.mod"
(cd "$T" && clean_gomod)
check "toolchain removed" test -z "$(grep toolchain "$T/go.mod")"
check "go kept" grep -q "^go 1.25.0" "$T/go.mod"

# === load_state ===
echo "load_state"
check "missing fails" ! load_state /tmp/nonexistent-cve-test.env
printf 'REPO="%s"\nBRANCH="devel"\n' "$T" > "$T/s.env"
check "loads vars" bash -c "source '$SCRIPT_DIR/lib.sh'; load_state '$T/s.env' && [[ \$BRANCH = devel ]]"

# === insert_grype_ignore ===
echo "insert_grype_ignore"
cp "$REPO_ROOT/.grype.yaml" "$T/g.yaml"
insert_grype_ignore "$T/g.yaml" GHSA-test-1234 example.com/pkg "Test reason"
check "before exclude" test "$(grep -n GHSA-test-1234 "$T/g.yaml" | cut -d: -f1)" -lt "$(grep -n '^exclude:' "$T/g.yaml" | cut -d: -f1)"
check "entry present" grep -q GHSA-test-1234 "$T/g.yaml"
check "original kept" grep -q CVE-2015-5237 "$T/g.yaml"
printf -- '---\nignore:\n  - vulnerability: CVE-1\n    package:\n      name: x\n' > "$T/no-exc.yaml"
insert_grype_ignore "$T/no-exc.yaml" GHSA-append example.com/other "No exclude"
check "appends" grep -q GHSA-append "$T/no-exc.yaml"

# === detect.sh (real repo) ===
echo "detect.sh"
D=$("$SCRIPT_DIR/detect.sh" "$REPO_ROOT" devel 2>&1) || true
check "detects branch" grep -q "Branch: devel" <<< "$D"
S=$(tail -1 <<< "$D")
check "creates state" test -f "$S"; rm -f "$S"
D=$("$SCRIPT_DIR/detect.sh" "$REPO_ROOT" 0.23 2>&1) || true
check "normalizes 0.23" grep -q "release-0.23" <<< "$D"
rm -f "$(tail -1 <<< "$D")" 2>/dev/null
check "bad repo fails" ! "$SCRIPT_DIR/detect.sh" /nonexistent devel
check "non-git fails" ! "$SCRIPT_DIR/detect.sh" /tmp devel

# === locate.sh (real repo, inline state) ===
echo "locate.sh"
printf 'REPO="%s"\nBRANCH="devel"\nCVE_SCRIPTS="%s"\n' "$REPO_ROOT" "$SCRIPT_DIR" > "$T/loc.env"
L=$(bash "$SCRIPT_DIR/locate.sh" "$T/loc.env" k8s.io/client-go 2>&1) || true
check "finds in go.mod" grep -q "Found in:" <<< "$L"
L=$(bash "$SCRIPT_DIR/locate.sh" "$T/loc.env" github.com/golangci/golangci-lint 2>&1) || true
check "finds in tools" grep -q "tools" <<< "$L"
check "missing fails" ! bash "$SCRIPT_DIR/locate.sh" "$T/loc.env" nonexistent/pkg >/dev/null

# === Summary ===
echo ""
TOTAL=$((PASS + FAIL))
echo "$PASS/$TOTAL passed"
if [[ "$FAIL" -gt 0 ]]; then echo "$FAIL FAILED"; exit 1; fi
