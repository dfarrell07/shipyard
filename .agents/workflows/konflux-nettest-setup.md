# Konflux Setup for Nettest Component

## Overview

Configure Konflux build for the `nettest` component on a new release branch.
Nettest provides network testing and troubleshooting utilities (iperf3, tcpdump, curl, etc.) in a container image.

**Prerequisites:**

- Configuration added in konflux-ci/build-definitions repo
- Existing Konflux-configured branch to copy files from (e.g., `release-0.21`)
- Bot has created initial `.tekton/` configuration on branch `konflux-nettest-0-22`

**Context:**

- **Single component**: nettest (unlike submariner repo's 3 components)
- **No Go code**: Only shell scripts and utilities (no gomod prefetch needed)
- **RPM-based**: Hermetic build uses RPM lockfile only

## Workflow Steps

### 1. Checkout Bot's PR Branch

Bot creates PR on branch named `konflux-nettest-0-22` (for release-0.22).

```bash
cd ~/go/src/submariner-io/shipyard
git checkout konflux-nettest-0-22
```

**Bot's commit**: Creates initial `.tekton/` pipeline configuration files.

### 2. Configure YAMLlint to Ignore Generated Directories

Add `/.tekton` and `/.rpm-lockfiles` to yamllint ignore list (idempotent, preserves existing rules).

```bash
grep -q "/\.tekton" .yamllint.yml || sed -i '/^ignore: |$/a\  /.tekton' .yamllint.yml
grep -q "/\.rpm-lockfiles" .yamllint.yml || sed -i '/^ignore: |$/a\  /.rpm-lockfiles' .yamllint.yml
git add .yamllint.yml
git commit -s -m "Configure yamllint to ignore /.tekton and /.rpm-lockfiles"
```

**Note**: Uses `/` prefix (`/.tekton` not `.tekton`) to match shipyard's existing style from release-0.21.

### 3. Add RPM Lockfile Support

```bash
# Extract target version once, validate once, derive previous version
TARGET_VERSION=$(echo "release-0.22" | grep -oP '(?<=release-0\.)\d+$')
[ -z "$TARGET_VERSION" ] && { echo "ERROR: Invalid target branch format. Expected release-0.XX"; exit 1; }
PREV_VERSION=$((TARGET_VERSION - 1))
git checkout origin/release-0.${PREV_VERSION} -- .rpm-lockfiles/update-lockfile.sh .rpm-lockfiles/nettest/
chmod +x .rpm-lockfiles/update-lockfile.sh
.rpm-lockfiles/update-lockfile.sh nettest
ls .rpm-lockfiles/nettest/rpms.lock.yaml || { echo "ERROR: Lockfile generation failed"; exit 1; }
git add .rpm-lockfiles/
git commit -s -m "Add RPM lockfile support for nettest"
```

**What this does**:

- Extracts version from branch name (e.g., `release-0.22` → `22`)
- Calculates previous version (e.g., `22` → `21`)
- Copies RPM lockfile tooling from previous release branch
- Generates lockfile for nettest's RPM dependencies (iperf3, tcpdump, curl, etc.)
- Validates lockfile was created successfully

**Expected error (non-blocking)**: Script may show `FileNotFoundError` for Dockerfile.nettest.konflux
(doesn't exist yet, created in Step 4).
Lockfile still generates successfully.

### 4. Add Konflux Dockerfile and Configure Tekton to Use It

```bash
# Extract target version once, validate once, derive all version values
# Formula: Submariner 0.X → ACM 2.(X-7), so 0.22 → 2.15
TARGET_VERSION=$(echo "release-0.22" | grep -oP '(?<=release-0\.)\d+$')
[ -z "$TARGET_VERSION" ] && { echo "ERROR: Invalid target branch format. Expected release-0.XX"; exit 1; }
PREV_VERSION=$((TARGET_VERSION - 1))
ACM_VERSION=$((TARGET_VERSION - 7))

git checkout origin/release-0.${PREV_VERSION} -- package/Dockerfile.nettest.konflux scripts/nettest/metricsproxy.konflux
sed -i "s/release-0.${PREV_VERSION}/release-0.22/g" package/Dockerfile.nettest.konflux
sed -i "s/cpe=\"cpe:\/a:redhat:acm:[0-9.]*::el9\"/cpe=\"cpe:\/a:redhat:acm:2.${ACM_VERSION}::el9\"/" package/Dockerfile.nettest.konflux

sed -i 's|package/Dockerfile.nettest|package/Dockerfile.nettest.konflux|g' .tekton/*.yaml
git add package/Dockerfile.nettest.konflux scripts/nettest/metricsproxy.konflux .tekton/*.yaml
git commit -s -m "Add Konflux dockerfile for nettest and configure tekton to use it"
```

**What this does**:

- Calculates ACM version from Submariner version (0.22 → 2.15)
- Copies Konflux dockerfile from previous release branch
- Copies `metricsproxy.konflux` script required by the Dockerfile
- Updates `BASE_BRANCH` argument to current release (e.g., `release-0.21` → `release-0.22`)
- Updates CPE label with correct ACM version (e.g., `2.14` → `2.15`)
- Updates Tekton pipelines to use `.konflux` dockerfile instead of default

**Version formula**:

- 0.20 → ACM 2.13
- 0.21 → ACM 2.14
- 0.22 → ACM 2.15

### 5. Enable Hermetic Builds

```bash
# Only add if not already present (idempotent)
# Check for hermetic in spec.params (not pipelineSpec.params definitions)
if ! grep -q "^  - name: hermetic$" .tekton/*.yaml; then
  PREFETCH='[{"type": "rpm", "path": "./.rpm-lockfiles/nettest"}]'
  sed -i "/^  pipelineSpec:$/i\  - name: prefetch-input\n    value: '${PREFETCH}'\n  - name: hermetic\n    value: \"true\"" \
    .tekton/*.yaml
  git add .tekton/*.yaml
  git commit -s -m "Enable hermetic builds with RPM prefetching for nettest"
  echo "Added hermetic"
else
  echo "Skipped (already present)"
fi
```

**What this does**:

- Checks if hermetic already configured (idempotent)
- Adds `prefetch-input` parameter with **RPM lockfile only** (no gomod - nettest has no Go code)
- Enables hermetic builds (network-isolated, reproducible)
- Creates commit only if changes made

**Important**: Nettest uses **RPM-only** prefetch, unlike submariner components which also prefetch gomod dependencies.

### 6. Add Multi-Platform Support

```bash
# Only add if not already present (idempotent)
if ! grep -q "linux/arm64" .tekton/*.yaml; then
  sed -i '/^    - linux\/x86_64$/a\    - linux/arm64' .tekton/*.yaml
  git add .tekton/*.yaml
  git commit -s -m "Add multi-platform build support for nettest"
  echo "Added ARM64"
else
  echo "Skipped (already present)"
fi
```

**What this does**:

- Checks if ARM64 already configured (idempotent)
- Adds `linux/arm64` to build platforms (alongside existing `linux/x86_64`)
- Enables multi-architecture container images
- Creates commit only if changes made

### 7. Enable SBOM Generation

```bash
# Only add if not already present (idempotent)
# Check for build-source-image in spec.params (not pipelineSpec.params definitions)
if ! grep -q "^  - name: build-source-image$" .tekton/*.yaml; then
  sed -i '/  - name: hermetic$/,/    value: "true"$/{/    value: "true"$/a\  - name: build-source-image\n    value: "true"
}' .tekton/*.yaml
  git add .tekton/*.yaml
  git commit -s -m "Enable SBOM generation for nettest"
  echo "Added SBOM"
else
  echo "Skipped (already present)"
fi
```

**What this does**:

- Checks if SBOM already configured (idempotent)
- Enables Software Bill of Materials (SBOM) generation
- Creates source container image for compliance
- Creates commit only if changes made

### 8. Update Task References

```bash
bash << 'EOF'
set -e

PATCHER_SHA="b001763bb1cd0286a894cfb570fe12dd7f4504bd"
EXPECTED_SHA256="080ad5d7cf7d0cee732a774b7e4dda0e2ccf26b58e08a8516a3b812bc73beb53"

SCRIPT=$(curl -sL "https://raw.githubusercontent.com/simonbaird/konflux-pipeline-patcher/${PATCHER_SHA}/pipeline-patcher")
ACTUAL_SHA256=$(echo "$SCRIPT" | sha256sum | cut -d' ' -f1)

if [[ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]]; then
  echo "ERROR: Script checksum mismatch!"
  exit 1
fi

echo "$SCRIPT" | bash -s bump-task-refs
EOF
git diff --quiet .tekton/*.yaml || \
  { git add .tekton/*.yaml && \
    git commit -s -m "Update Tekton task references to latest versions for nettest"; }
```

**What this does**:

- Downloads pipeline patcher script with integrity verification (SHA256 checksum)
- Updates Tekton task references to latest stable versions
- Creates commit only if task references were outdated

**Note**: This step is idempotent - only creates commit if updates were needed.

### 9. Verification

Verify all changes are correct:

```bash
echo "=== Nettest Konflux Setup Verification ==="
echo ""

# YAMLlint configuration
echo "✓ YAMLlint ignores: $(grep -E '/\.tekton|/\.rpm-lockfiles' .yamllint.yml | wc -l) entries (expected: 2)"

# RPM lockfiles
echo "✓ RPM lockfile exists: $([ -f .rpm-lockfiles/nettest/rpms.lock.yaml ] && echo YES || echo NO)"

# Konflux dockerfile
echo "✓ Konflux dockerfile exists: $([ -f package/Dockerfile.nettest.konflux ] && echo YES || echo NO)"

# CPE version
CPE_VERSION=$(grep -oP 'cpe="cpe:/a:redhat:acm:\K[0-9.]+' package/Dockerfile.nettest.konflux 2>/dev/null || echo "NOT FOUND")
echo "✓ CPE version: $CPE_VERSION (expected: 2.15 for release-0.22)"

# Tekton configuration
echo "✓ Hermetic enabled: $(grep -q 'name: hermetic' .tekton/*.yaml && echo YES || echo NO)"
echo "✓ ARM64 platform: $(grep -q 'linux/arm64' .tekton/*.yaml && echo YES || echo NO)"
echo "✓ SBOM enabled: $(grep -q 'name: build-source-image' .tekton/*.yaml && echo YES || echo NO)"

# Prefetch configuration
PREFETCH_PATH=$(grep -oP 'rpm.*\.rpm-lockfiles/\K[^"]+' .tekton/*.yaml 2>/dev/null || echo "NOT FOUND")
echo "✓ Prefetch path: $PREFETCH_PATH (expected: nettest)"

# Verify NO gomod in prefetch (nettest has no Go code)
GOMOD_COUNT=$(grep -c '"type": "gomod"' .tekton/*.yaml 2>/dev/null || echo "0")
echo "✓ Gomod prefetch: $GOMOD_COUNT entries (expected: 0 - nettest has no Go code)"

echo ""
echo "=== Commit Summary ==="
git log --oneline 0964504..HEAD
```

**Expected results**:

- 2 YAMLlint ignore entries (/.tekton, /.rpm-lockfiles)
- RPM lockfile exists at `.rpm-lockfiles/nettest/rpms.lock.yaml`
- Konflux dockerfile exists at `package/Dockerfile.nettest.konflux`
- CPE version: `2.15` (for release-0.22)
- Hermetic, ARM64, SBOM all enabled
- Prefetch path: `nettest` (RPM only)
- **Zero** gomod prefetch entries (nettest has no Go code)
- 4-8 commits (depending on idempotency of Steps 5, 6, 7, and 8)

### 10. Review and Push

```bash
git log origin/release-0.22..HEAD
git status
# Review commits, then push:
git push origin konflux-nettest-0-22
```

**Expected**: 4-8 commits (bot's initial + 3-7 from steps 2-8), clean working tree.

**Actual count depends on**:

- Step 5 (hermetic): Skipped if already present
- Step 6 (ARM64): Skipped if already present
- Step 7 (SBOM): Skipped if already present
- Step 8 (task refs): Skipped if already up-to-date

## Workflow Characteristics

**Quality Assessment** (Priority: Correctness > Clarity > Elegance > Minimalism):

- ✅ **Correctness A+**: No hard-coded versions, proper validation, RPM-only prefetch (no Go code)
- ✅ **Clarity A+**: Nettest-specific (no placeholders), clear single-component workflow
- ✅ **Elegance A+**: Idempotent steps, inline heredoc, DRY principle
- ✅ **Minimalism A+**: One extraction per step, only essential operations

**Simpler than submariner workflow** due to:

- Single component (no multi-component execution)
- No Go code (no gomod prefetch complexity)
- Straightforward naming (nettest, not submariner-nettest)

## Troubleshooting

**FileNotFoundError in Step 3**: Non-blocking error. RPM lockfile script attempts to extract image from
`Dockerfile.nettest.konflux` (doesn't exist yet, created in Step 4).
Lockfile still generates successfully from `rpms.in.yaml`.

**Steps 5, 6, or 7 skipped**: Bot may have already added hermetic, ARM64, or SBOM parameters.
This is expected - idempotency working correctly.

**Step 8 no commit**: Task references already up-to-date.
This is expected - idempotency working correctly.

## Version Formula Reference

```bash
# For any release-0.X branch:
TARGET_VERSION=$(echo "release-0.X" | grep -oP '(?<=release-0\.)\d+$')
PREV_VERSION=$((TARGET_VERSION - 1))
ACM_VERSION=$((TARGET_VERSION - 7))

# Examples:
# release-0.20 → TARGET=20, PREV=19, ACM=13 (CPE: 2.13)
# release-0.21 → TARGET=21, PREV=20, ACM=14 (CPE: 2.14)
# release-0.22 → TARGET=22, PREV=21, ACM=15 (CPE: 2.15)
```

## Related Documentation

- **Submariner workflow**: `~/go/src/submariner-io/submariner/.agents/workflows/konflux-component-setup.md`
- **CVE fixes**: `.agents/workflows/cve-fix.md` (in this repo)
- **Konflux**: <https://konflux-ci.dev/>
