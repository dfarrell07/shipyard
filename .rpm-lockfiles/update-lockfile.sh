#!/bin/bash
#
# Regenerates RPM lockfiles for Konflux hermetic builds.
#
# Usage:
#   ./.rpm-lockfiles/update-lockfile.sh           # Update all components
#   ./.rpm-lockfiles/update-lockfile.sh <name>    # Update single component
#
# Prerequisites:
#   - Entitlement certs in /etc/pki/entitlement/ (subscription-manager)
#   - Registry auth: podman login registry.redhat.io
#   - Cert IDs in .repo files must match your current certificates
#
# If cert IDs mismatch, update them:
#   NEW_ID=$(basename "$(ls /etc/pki/entitlement/*.pem | grep -v key | head -1)" .pem)
#   find .rpm-lockfiles -name "*.repo" -exec sed -i "s/[0-9]\{19\}/$NEW_ID/g" {} \;

set -euo pipefail

SCRIPT_DIR=$(dirname "$(realpath "$0")")
REPO_ROOT=$(dirname "$SCRIPT_DIR")

# Verify entitlement certificates
if ! ls /etc/pki/entitlement/*.pem &>/dev/null; then
  echo "ERROR: No entitlement certs in /etc/pki/entitlement/"
  echo "Run: subscription-manager register --org=ORG --activationkey=KEY"
  echo "Then: subscription-manager refresh"
  exit 1
fi

# Verify registry authentication
if [[ ! -s "${HOME}/.docker/config.json" ]]; then
  echo "ERROR: No registry auth at ~/.docker/config.json"
  echo "Run: podman login registry.redhat.io"
  exit 1
fi

# Verify cert IDs in .repo files match current certificate
CURRENT_CERT_ID=$(basename "$(ls /etc/pki/entitlement/*.pem | grep -v key | head -1)" .pem)
REPO_CERT_IDS=$(grep -h "sslclientcert.*/[0-9]*.pem" "$REPO_ROOT/.rpm-lockfiles"/*/*.repo 2>/dev/null \
  | sed 's/.*\/\([0-9]*\)\.pem/\1/' | sort -u || true)

for id in $REPO_CERT_IDS; do
  if [[ "$id" != "$CURRENT_CERT_ID" ]]; then
    echo "ERROR: Cert ID mismatch in .repo files"
    echo "Current: $CURRENT_CERT_ID, Found: $id"
    echo "Fix: find .rpm-lockfiles -name '*.repo' -exec sed -i 's/$id/$CURRENT_CERT_ID/g' {} \\;"
    exit 1
  fi
done

# Copy certs to temp dir (avoids SELinux issues with container mounts)
CERTS_DIR=$(mktemp -d)
trap 'rm -rf "$CERTS_DIR"' EXIT
cp -r /etc/pki/entitlement/* "$CERTS_DIR/"

update_lockfile() {
  local component=$1
  local lockfile_dir="$REPO_ROOT/.rpm-lockfiles/$component"

  if [[ ! -d "$lockfile_dir" ]]; then
    echo "Warning: $component not found, skipping"
    return
  fi

  # Validate containerfile exists if referenced
  local containerfile
  containerfile=$(grep "containerfile:" "$lockfile_dir/rpms.in.yaml" 2>/dev/null | sed 's/.*containerfile: *//' || true)
  if [[ -n "$containerfile" && ! -f "$lockfile_dir/$containerfile" ]]; then
    echo "ERROR: Containerfile not found: $lockfile_dir/$containerfile"
    return 1
  fi

  echo "--- Updating $component ---"

  podman run --rm \
    -v "$REPO_ROOT:/workspace:z" \
    -v "$CERTS_DIR:/etc/pki/entitlement:ro,Z" \
    -v "${HOME}/.docker/config.json:/run/containers/0/auth.json:ro,Z" \
    registry.access.redhat.com/ubi9/ubi:latest \
    bash -c "
      set -x
      cd /workspace/.rpm-lockfiles/$component
      dnf install -y python3-pip git skopeo
      pip3 install git+https://github.com/konflux-ci/rpm-lockfile-prototype.git
      rpm-lockfile-prototype --allowerasing rpms.in.yaml
    "

  echo "--- $component updated ---"
}

if [[ $# -eq 0 ]]; then
  for dir in "$REPO_ROOT/.rpm-lockfiles"/*/; do
    [[ -f "$dir/rpms.in.yaml" ]] && update_lockfile "$(basename "$dir")"
  done
elif [[ $# -eq 1 ]]; then
  update_lockfile "$1"
else
  echo "Usage: $0 [component-name]" >&2
  exit 1
fi
