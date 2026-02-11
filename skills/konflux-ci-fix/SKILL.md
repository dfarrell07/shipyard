---
name: konflux-ci-fix
description: Diagnose and fix Konflux CI failures in Submariner repositories. Supports PR-based and branch-based execution. Arguments are optional and order-independent.
version: 1.0.0
argument-hint: "[branch|PR-###] [repo]"
user-invocable: true
allowed-tools: Bash, Read, Edit, Grep, Glob
context: fork
---

# Konflux CI Fix Workflow

Diagnose and fix Konflux CI failures by updating Tekton task references to latest versions.

**Usage:**

- `/konflux-ci-fix` - current repo, current branch
- `/konflux-ci-fix 0.21` - current repo, specified branch (short form)
- `/konflux-ci-fix PR-1234` - current repo, specific PR
- `/konflux-ci-fix ../submariner-operator` - specified repo, current branch
- `/konflux-ci-fix release-0.21 ../submariner-operator` - both specified (order doesn't matter)
- `/konflux-ci-fix PR-1234 ../lighthouse` - PR and repo (order doesn't matter)

**Arguments** (both optional, order-independent):

- `branch|PR-###`: Branch name (e.g., `0.21`, `release-0.21`) or PR number (e.g., `PR-1234`, `pr-1234`)
- `repo`: Path to repository (starts with `/`, `./`, `../`, `~/`, or is existing directory)

**Working with multiple repositories:** Accepts repository and branch/PR arguments to fix Konflux issues across different repositories.

Each invocation is independent (isolated execution context). Multiple invocations run sequentially - one completes before the next starts.

---

## Step 0: Prerequisites Check

Verify required tools and authentication before proceeding.

```bash
# Check required tools
MISSING_TOOLS=()

command -v gh &>/dev/null || MISSING_TOOLS+=("gh")
command -v oc &>/dev/null || MISSING_TOOLS+=("oc")
command -v jq &>/dev/null || MISSING_TOOLS+=("jq")
command -v curl &>/dev/null || MISSING_TOOLS+=("curl")

if [[ ${#MISSING_TOOLS[@]} -gt 0 ]]; then
  echo "ERROR: Missing required tools: ${MISSING_TOOLS[*]}"
  echo ""
  echo "Installation instructions:"
  [[ " ${MISSING_TOOLS[*]} " =~ " gh " ]] && echo "  gh: https://cli.github.com/manual/installation"
  [[ " ${MISSING_TOOLS[*]} " =~ " oc " ]] && echo "  oc: https://docs.openshift.com/container-platform/latest/cli_reference/openshift_cli/getting-started-cli.html"
  [[ " ${MISSING_TOOLS[*]} " =~ " jq " ]] && echo "  jq: https://jqlang.github.io/jq/download/"
  [[ " ${MISSING_TOOLS[*]} " =~ " curl " ]] && echo "  curl: included in most systems"
  exit 1
fi

# Check authentication
if ! gh auth status &>/dev/null; then
  echo "ERROR: Not authenticated with GitHub"
  echo "Run: gh auth login"
  exit 1
fi

if ! oc whoami &>/dev/null; then
  echo "ERROR: Not authenticated with Konflux cluster"
  echo "Run: oc login --web https://api.kflux-prd-rh02.0fk9.p1.openshiftapps.com:6443/"
  exit 1
fi

echo "Prerequisites verified: gh, oc, jq, curl"
```

---

## Step 1: Detect Repository and Target

Parse arguments to determine repository path and target (branch or PR).

```bash
# Parse arguments: [repo] [branch|PR-###] in any order
read -r ARG1 ARG2 REST <<<"$ARGUMENTS"

if [[ -n "$REST" ]]; then
  echo "ERROR: Too many arguments. Usage: /konflux-ci-fix [branch|PR-###] [repo]"
  exit 1
fi

# Classify arguments
REPO=""
TARGET=""
PR_NUMBER=""

for arg in "$ARG1" "$ARG2"; do
  [[ -z "$arg" ]] && continue

  # Expand tilde for home directory paths
  arg="${arg/#\~/$HOME}"

  # Check if it's a PR number (PR-1234 or pr-1234)
  if [[ "$arg" =~ ^[Pp][Rr]-([0-9]+)$ ]]; then
    [[ -n "$TARGET" ]] && { echo "ERROR: Multiple targets specified"; exit 1; }
    PR_NUMBER="${BASH_REMATCH[1]}"
    TARGET="PR-${PR_NUMBER}"
  # Check if it's a path (repo)
  elif [[ "$arg" =~ ^/ ]] || [[ "$arg" =~ ^\./ ]] || [[ "$arg" =~ ^\.\./ ]] || [[ -d "$arg" ]]; then
    [[ -n "$REPO" ]] && { echo "ERROR: Multiple repositories specified"; exit 1; }
    REPO="$arg"
  # Otherwise it's a branch
  else
    [[ -n "$TARGET" ]] && { echo "ERROR: Multiple targets specified"; exit 1; }
    TARGET="$arg"
  fi
done

# Apply defaults
REPO="${REPO:-.}"

# Validate repo exists and is git repo
if ! [[ -d "$REPO" ]]; then
  echo "ERROR: Repository not found: $REPO"
  exit 1
fi

if ! git -C "$REPO" rev-parse --git-dir &>/dev/null; then
  echo "ERROR: Not a git repository: $REPO"
  exit 1
fi

# Change to repository directory
if ! [[ "$REPO" = "." ]]; then
  cd "$REPO" || {
    echo "ERROR: Cannot change to directory: $REPO"
    exit 1
  }
  echo "Working in repository: $REPO"
fi

# Determine base branch
if [[ -n "$PR_NUMBER" ]]; then
  # Get base branch from PR
  BASE_BRANCH=$(gh pr view "$PR_NUMBER" --json baseRefName --jq '.baseRefName' 2>/dev/null)
  if [[ -z "$BASE_BRANCH" ]]; then
    echo "ERROR: Could not get base branch for PR #$PR_NUMBER"
    exit 1
  fi
  echo "Target: PR #$PR_NUMBER (base: $BASE_BRANCH)"
else
  # Use specified branch or current branch
  if [[ -z "$TARGET" ]]; then
    BASE_BRANCH=$(git branch --show-current 2>/dev/null)
    if [[ -z "$BASE_BRANCH" ]]; then
      echo "ERROR: Not on a branch (detached HEAD). Specify branch or PR explicitly."
      exit 1
    fi
    echo "Using current branch: $BASE_BRANCH"
  else
    BASE_BRANCH="$TARGET"
  fi

  # Normalize short version to full branch name (0.22 → release-0.22)
  if [[ "$BASE_BRANCH" =~ ^[0-9]+\.[0-9]+$ ]]; then
    BASE_BRANCH="release-${BASE_BRANCH}"
    echo "Normalized to branch: $BASE_BRANCH"
  fi

  echo "Target: branch $BASE_BRANCH"
fi

# Save original branch/commit for cleanup
ORIGINAL_REF=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
if [[ "$ORIGINAL_REF" == "HEAD" ]]; then
  ORIGINAL_REF=$(git rev-parse HEAD)
fi
echo "$ORIGINAL_REF" > /tmp/konflux-original-ref.txt

# Save BASE_BRANCH and PR_NUMBER for use in subsequent steps
echo "$BASE_BRANCH" > /tmp/konflux-base-branch.txt
echo "${PR_NUMBER:-}" > /tmp/konflux-pr-number.txt

# Fetch to ensure we have latest remote refs
if ! git fetch 2>/dev/null; then
  echo "WARNING: git fetch failed. Continuing with cached remote state."
fi

# Verify .tekton directory exists on target branch
if ! git ls-tree -d "origin/$BASE_BRANCH" .tekton &>/dev/null; then
  echo "ERROR: No .tekton directory found on $BASE_BRANCH"
  echo "This branch doesn't appear to have Konflux CI configured."
  echo ""
  echo "Note: .tekton files must exist on the target branch, not necessarily on your current branch."
  exit 1
fi
```

---

## Step 2: Query Snapshots and Diagnose

Query Konflux for the most recent snapshot and extract diagnostic information.

```bash
# Load variables from Step 1
BASE_BRANCH=$(cat /tmp/konflux-base-branch.txt 2>/dev/null)
PR_NUMBER=$(cat /tmp/konflux-pr-number.txt 2>/dev/null)

echo ""
echo "=== Querying Konflux Snapshots ==="

# Build snapshot query based on target type
if [[ -n "$PR_NUMBER" ]]; then
  # Query by PR number
  oc get snapshots -n submariner-tenant \
    -l "pac.test.appstudio.openshift.io/pull-request=${PR_NUMBER}" \
    --sort-by=.metadata.creationTimestamp \
    -o json > /tmp/snapshots.json
else
  # Query by branch - normalize branch name for label (release-0.21 → 0-21)
  BRANCH_LABEL=$(echo "$BASE_BRANCH" | sed 's/release-//; s/\./-/g')
  oc get snapshots -n submariner-tenant \
    -l "appstudio.openshift.io/application=submariner-${BRANCH_LABEL}" \
    --sort-by=.metadata.creationTimestamp \
    -o json > /tmp/snapshots.json
fi

# Get most recent snapshot (last in sorted list)
SNAPSHOT=$(jq -r '.items[-1].metadata.name' /tmp/snapshots.json 2>/dev/null)

if [[ -z "$SNAPSHOT" ]] || [[ "$SNAPSHOT" == "null" ]]; then
  echo "ERROR: No snapshots found for target: $TARGET"
  echo "Possible causes:"
  echo "  - No builds have run yet"
  echo "  - Wrong branch name (check branch exists and has Konflux config)"
  echo "  - Wrong PR number"
  exit 1
fi

# Extract snapshot metadata
BUILD_LOGS=$(oc get snapshot "$SNAPSHOT" -n submariner-tenant \
  -o jsonpath='{.metadata.annotations.pac\.test\.appstudio\.openshift\.io/log-url}' 2>/dev/null)

oc get snapshot "$SNAPSHOT" -n submariner-tenant \
  -o jsonpath='{.metadata.annotations.test\.appstudio\.openshift\.io/status}' \
  > /tmp/test-status.json 2>/dev/null

TEST_PLR=$(jq -r '.[].testPipelineRunName' /tmp/test-status.json 2>/dev/null)
TEST_DETAILS=$(jq -r '.[] | "\(.scenario): \(.status) - \(.details)"' /tmp/test-status.json 2>/dev/null)
OVERALL_STATUS=$(oc get snapshot "$SNAPSHOT" -n submariner-tenant \
  -o jsonpath='{.status.conditions[?(@.type=="AppStudioTestSucceeded")].message}' 2>/dev/null)

# Save snapshot name and test pipeline run for later steps
echo "$SNAPSHOT" > /tmp/konflux-snapshot-name.txt
echo "$TEST_PLR" > /tmp/konflux-test-plr.txt

# Display diagnostic information
echo "Snapshot: $SNAPSHOT"
echo "Build logs: $BUILD_LOGS"
echo ""
echo "Test results:"
echo "$TEST_DETAILS"
echo ""
echo "Test logs: https://konflux-ui.apps.kflux-prd-rh02.0fk9.p1.openshiftapps.com/ns/submariner-tenant/pipelinerun/$TEST_PLR/logs"
echo ""
echo "Overall status: $OVERALL_STATUS"
echo ""
```

---

## Step 3: Analyze Enterprise Contract Logs

Prompt user to download EC logs and analyze violations.

```bash
# Load variables from previous steps
SNAPSHOT=$(cat /tmp/konflux-snapshot-name.txt 2>/dev/null)
TEST_PLR=$(cat /tmp/konflux-test-plr.txt 2>/dev/null)

echo "=== Enterprise Contract Log Analysis ==="
echo ""

# Find existing log
LOG_FILE=$(ls -t ~/Downloads/submariner-enterprise-*.log 2>/dev/null | head -1)

# Handle existing log
if [[ -n "$LOG_FILE" ]] && [[ -n "$SNAPSHOT" ]]; then
  # Check if existing log matches snapshot
  if grep -q "$SNAPSHOT" "$LOG_FILE" 2>/dev/null; then
    echo "Found existing EC log: $LOG_FILE"

    # Calculate and show age
    FILE_TIME=$(stat -c %Y "$LOG_FILE" 2>/dev/null || stat -f %m "$LOG_FILE" 2>/dev/null || echo 0)
    CURRENT_TIME=$(date +%s)
    AGE_HOURS=$(( (CURRENT_TIME - FILE_TIME) / 3600 ))

    echo "  Snapshot: $SNAPSHOT ✓"
    echo "  File age: $AGE_HOURS hours"

    if [[ $AGE_HOURS -gt 4 ]]; then
      echo "  ⚠️  Log is $AGE_HOURS hours old"
    fi

    echo ""
    read -p "Use this log? [Y/n] " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Nn]$ ]]; then
      LOG_FILE=""
    fi
  else
    # Existing log doesn't match snapshot
    echo "Found EC log but it doesn't match snapshot $SNAPSHOT"
    LOG_FILE=""
  fi
elif [[ -n "$LOG_FILE" ]] && [[ -z "$SNAPSHOT" ]]; then
  # Log exists but can't verify without snapshot
  echo "Found EC log but cannot verify (snapshot name not available)"
  LOG_FILE=""
fi

# Download if needed
if [[ -z "$LOG_FILE" ]]; then
  echo "EC logs are too large to fetch via 'oc logs'. You must download them manually."
  echo ""
  echo "  Snapshot: $SNAPSHOT"
  echo "  Test run: $TEST_PLR"
  echo "  URL: https://konflux-ui.apps.kflux-prd-rh02.0fk9.p1.openshiftapps.com/ns/submariner-tenant/pipelinerun/$TEST_PLR/logs"
  echo ""
  echo "To download:"
  echo "  1. Open URL above"
  echo "  2. Click download icon (⬇️) and save to ~/Downloads/"
  echo ""
  read -p "Press Enter after downloading EC log from $TEST_PLR..."
  echo ""

  # Find downloaded log
  LOG_FILE=$(ls -t ~/Downloads/submariner-enterprise-*.log 2>/dev/null | head -1)
  if [[ -z "$LOG_FILE" ]]; then
    echo "ERROR: No EC log found in ~/Downloads/"
    echo "Expected pattern: submariner-enterprise-*.log"
    exit 1
  fi
fi

echo "Using EC log: $LOG_FILE"

# Single verification - log must contain snapshot name
if [[ -n "$SNAPSHOT" ]] && ! grep -q "$SNAPSHOT" "$LOG_FILE" 2>/dev/null; then
  echo ""
  echo "ERROR: Log doesn't match snapshot"
  echo "  Expected: $SNAPSHOT"
  echo "  Test run: $TEST_PLR"
  echo ""
  echo "Please download from: https://konflux-ui.apps.kflux-prd-rh02.0fk9.p1.openshiftapps.com/ns/submariner-tenant/pipelinerun/$TEST_PLR/logs"
  exit 1
fi

# Extract report section (between "Success:" and "DEBUG OUTPUT")
sed -n '/^[[:space:]]*Success: /,/^----- DEBUG OUTPUT -----/p' "$LOG_FILE" > /tmp/ec-report-full.txt
head -n -1 /tmp/ec-report-full.txt > /tmp/ec-report.txt

# Save for verification step
cp /tmp/ec-report.txt /tmp/konflux-ec-report-before.txt

echo ""
echo "=== EC Report Analysis ==="
echo ""

# Show overall result
echo "Overall result:"
head -3 /tmp/ec-report.txt
echo ""

# Get all components from EC report
ALL_COMPONENTS=$(grep "^Name: " /tmp/ec-report.txt | sed 's/Name: //' | sort -u)
if [[ -n "$ALL_COMPONENTS" ]]; then
  COMPONENT_COUNT=$(echo "$ALL_COMPONENTS" | wc -l)
else
  COMPONENT_COUNT=0
fi

# Get components in current repo
REPO_COMPONENTS=$(git ls-tree --name-only "origin/$BASE_BRANCH" .tekton/ 2>/dev/null | \
  grep -- '-pull-request\.yaml$' | \
  sed 's|.tekton/\(.*\)-pull-request\.yaml|\1|')
if [[ -n "$REPO_COMPONENTS" ]]; then
  REPO_COMPONENT_COUNT=$(echo "$REPO_COMPONENTS" | wc -l)
else
  REPO_COMPONENT_COUNT=0
fi

# Count components NOT in current repo
OTHER_COMPONENT_COUNT=$((COMPONENT_COUNT - REPO_COMPONENT_COUNT))

echo "=== Multi-Repo Context ==="
echo "EC report contains $COMPONENT_COUNT component(s) across all Submariner repos."
echo "This run will fix $REPO_COMPONENT_COUNT component(s) in: $(basename $(pwd))"
if [[ $OTHER_COMPONENT_COUNT -gt 0 ]]; then
  echo "Note: EC report also contains $OTHER_COMPONENT_COUNT other component(s) from other repos."
  echo "Run /konflux-ci-fix on each repo to address all components."
fi
echo ""

# Show THIS repo's components
echo "Components in THIS repo:"
for component in $REPO_COMPONENTS; do
  VIOLATIONS=$(grep -A 2 "Name: ${component}\$" /tmp/ec-report.txt 2>/dev/null | grep -c "Violation" || echo "0")
  if [[ $VIOLATIONS -gt 0 ]]; then
    echo "  $component: $VIOLATIONS violations"
  else
    echo "  $component: No violations ✓"
  fi
done
echo ""

# Keep existing useful analysis
echo "Violations by type:"
grep -E "^[[:space:]]*(✕ \[Violation\]|› \[Warning\])" /tmp/ec-report.txt | sort | uniq -c | sort -rn
echo ""

echo "Tasks mentioned in violations:"
FAILING_TASKS=$(grep "Term:" /tmp/ec-report.txt 2>/dev/null | awk '{print $2}' | sort -u)
if [[ -n "$FAILING_TASKS" ]]; then
  echo "$FAILING_TASKS"
else
  echo "  None found in EC report"
fi
echo ""

# Save failing tasks for Step 5
echo "$FAILING_TASKS" > /tmp/konflux-failing-tasks.txt
```

---

## Step 3.5: Check for Existing Konflux Bot PRs

Check if Konflux bot has already proposed task updates that might fix the violations.

```bash
# Load variables from previous steps
BASE_BRANCH=$(cat /tmp/konflux-base-branch.txt 2>/dev/null)
FAILING_TASKS=$(cat /tmp/konflux-failing-tasks.txt 2>/dev/null)

# Query recent bot PRs for this base branch
# Note: Bot author includes cluster suffix (e.g., app/red-hat-konflux-kflux-prd-rh02)
# so we filter with jq prefix match instead of --author exact match
BOT_PRS=$(gh pr list --base "$BASE_BRANCH" --state open --json number,title,url,author \
  --jq '.[] | select(.author.login? // "" | startswith("app/red-hat-konflux")) | "#\(.number): \(.title) - \(.url)"' 2>/dev/null || true)

if [[ -n "$BOT_PRS" ]]; then
  echo ""
  echo "=== Existing Konflux Bot PRs ==="
  echo "$BOT_PRS"
  echo ""

  # Format failing tasks for display
  if [[ -n "$FAILING_TASKS" ]]; then
    echo "Tasks with violations:"
    echo "$FAILING_TASKS" | sed 's/^/  - /'
  else
    echo "Tasks with violations: None found"
  fi
  echo ""

  # Handle singular/plural messaging
  BOT_PR_COUNT=$(echo "$BOT_PRS" | wc -l)
  if [[ $BOT_PR_COUNT -eq 1 ]]; then
    PR_TEXT="PR"
    VERB_BE="is"
    PRONOUN="it's"
  else
    PR_TEXT="PRs"
    VERB_BE="are"
    PRONOUN="they're"
  fi

  echo "IMPORTANT: The bot $PR_TEXT above will likely have:"
  echo "  - Task SHA updates to fix these violations"
  echo "  - Version migrations (e.g., 0.2 -> 0.3 with breaking changes)"
  echo "  - Other automated updates from Konflux"
  echo ""
  echo "RECOMMENDED APPROACH:"
  echo "  1. Review the bot $PR_TEXT to see what updates are proposed"
  echo "  2. Merge the bot $PR_TEXT ($PRONOUN typically safe and well-tested)"
  echo "  3. Re-run this skill to verify violations are resolved"
  echo ""
  echo "Creating your own fix is only needed if:"
  echo "  - Bot $PR_TEXT $VERB_BE stale or incomplete"
  echo "  - You need custom changes beyond what the bot proposes"
  echo ""
  read -p "Do you want to merge the bot $PR_TEXT instead? [Y/n] " -n 1 -r
  echo
  if ! [[ $REPLY =~ ^[Nn]$ ]]; then
    echo ""
    echo "Exiting so you can review and merge the bot $PR_TEXT."
    echo ""
    echo "To merge:"
    echo "  gh pr merge <number> --auto --squash"
    echo ""
    echo "After merging, re-run this skill to verify the fix."
    exit 0
  fi
  echo ""
  echo "Continuing with creating your own fix..."
  echo "NOTE: This will create a PR that may conflict with the bot $PR_TEXT."
  echo ""
fi
```

---

## Step 4: Create Fix Branch

Create a fix branch from the base branch.

```bash
# Load variables from Step 1
BASE_BRANCH=$(cat /tmp/konflux-base-branch.txt 2>/dev/null)

echo "=== Creating Fix Branch ==="
echo ""

# Create fix branch name
DATE=$(date +%Y-%m-%d)
VERSION=$(echo "$BASE_BRANCH" | sed 's/release-//')
FIX_BRANCH="fix-${VERSION}-konflux-${DATE}"

# Add suffix if branch exists (-v2, -v3, etc.)
SUFFIX=""
while git show-ref --verify --quiet refs/heads/"${FIX_BRANCH}${SUFFIX}"; do
  if [[ -z "$SUFFIX" ]]; then
    SUFFIX="-v2"
  else
    NUM=${SUFFIX#-v}
    SUFFIX="-v$((NUM+1))"
  fi
done

FIX_BRANCH_FULL="${FIX_BRANCH}${SUFFIX}"

# Create branch from origin
if ! git checkout -b "$FIX_BRANCH_FULL" "origin/$BASE_BRANCH" 2>/dev/null; then
  echo "ERROR: Could not create fix branch from origin/$BASE_BRANCH"
  echo "Branch may not exist remotely."
  exit 1
fi

echo "Created fix branch: $FIX_BRANCH_FULL"
echo ""
```

---

## Step 5: Analyze and Update Task Versions

Check current task versions against latest, update versions, and run pipeline patcher for SHA updates.

```bash
# Pipeline patcher constants (for SHA verification later)
PATCHER_SHA="b001763bb1cd0286a894cfb570fe12dd7f4504bd"
EXPECTED_SHA256="080ad5d7cf7d0cee732a774b7e4dda0e2ccf26b58e08a8516a3b812bc73beb53"

echo "=== Analyzing Task Versions ==="
echo ""

# Get list of tasks to check (from EC report or all tasks in .tekton files)
FAILING_TASKS=$(cat /tmp/konflux-failing-tasks.txt 2>/dev/null)

if [[ -z "$FAILING_TASKS" ]]; then
  echo "No specific failing tasks identified. Checking all tasks in .tekton files..."
  # Extract all task references from .tekton files
  FAILING_TASKS=$(grep -h "quay.io/konflux-ci/tekton-catalog/task-" .tekton/*.yaml | \
    sed 's/.*task-\([^:]*\):.*/\1/' | sort -u)
fi

# Track which tasks need updates
declare -A TASK_UPDATES

for TASK in $FAILING_TASKS; do
  # Get current version from .tekton files
  CURRENT_VERSION=$(grep "task-${TASK}:" .tekton/*.yaml 2>/dev/null | head -1 | \
    sed 's/.*task-[^:]*:\([0-9.]*\).*/\1/')

  if [[ -z "$CURRENT_VERSION" ]]; then
    echo "  $TASK: not found in .tekton files (skipping)"
    continue
  fi

  # Query latest version from Quay
  LATEST_VERSION=$(curl -sL "https://quay.io/api/v1/repository/konflux-ci/tekton-catalog/task-${TASK}/tag/" 2>/dev/null | \
    jq -r '.tags[].name' 2>/dev/null | \
    grep -E "^[0-9]+\.[0-9]+$" | \
    sort -Vu | \
    tail -1)

  if [[ -z "$LATEST_VERSION" ]]; then
    echo "  $TASK: could not query latest version (API error)"
    continue
  fi

  # Compare versions (simple string comparison for major.minor)
  if [[ "$CURRENT_VERSION" != "$LATEST_VERSION" ]]; then
    echo "  $TASK: $CURRENT_VERSION → $LATEST_VERSION (update needed)"
    TASK_UPDATES["$TASK"]="$CURRENT_VERSION → $LATEST_VERSION"

    # Update version numbers in all .tekton files
    # Use portable sed -i for GNU/BSD compatibility
    for yaml_file in .tekton/*.yaml; do
      if grep -q "task-${TASK}:${CURRENT_VERSION}" "$yaml_file" 2>/dev/null; then
        sed -i.bak "s/task-${TASK}:${CURRENT_VERSION}/task-${TASK}:${LATEST_VERSION}/g" "$yaml_file"
        rm -f "${yaml_file}.bak"
      fi
    done
  else
    echo "  $TASK: $CURRENT_VERSION (already latest)"
  fi
done

echo ""

# Display update summary
if [[ ${#TASK_UPDATES[@]} -gt 0 ]]; then
  echo "Task version updates applied:"
  for task in "${!TASK_UPDATES[@]}"; do
    echo "  $task: ${TASK_UPDATES[$task]}"
  done
  echo ""
else
  echo "All task versions already up to date. Only SHAs will be updated."
  echo ""
fi

# Run pipeline patcher to update SHAs
echo "=== Updating Task SHAs ==="
echo ""
echo "Downloading pipeline patcher..."
SCRIPT=$(curl -sL "https://raw.githubusercontent.com/simonbaird/konflux-pipeline-patcher/${PATCHER_SHA}/pipeline-patcher" 2>/dev/null)

if [[ -z "$SCRIPT" ]]; then
  echo "ERROR: Failed to download pipeline patcher script"
  exit 1
fi

# Verify checksum for security
ACTUAL_SHA256=$(echo "$SCRIPT" | sha256sum | cut -d' ' -f1)

if [[ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]]; then
  echo "ERROR: Pipeline patcher checksum mismatch!"
  echo "Expected: $EXPECTED_SHA256"
  echo "Actual:   $ACTUAL_SHA256"
  echo "This may indicate a security issue. Aborting."
  exit 1
fi

echo "Checksum verified. Running pipeline patcher..."
echo "$SCRIPT" | bash -s bump-task-refs

echo ""
echo "Task references updated successfully"
```

---

## Step 6: Commit Changes

Stage .tekton files and create commit.

```bash
echo ""
echo "=== Committing Changes ==="
echo ""

# Stage all .tekton files
git add .tekton/*.yaml

# Display what will be committed
echo "Files to be committed:"
git diff --staged --stat
echo ""

# Verify expected files are staged
STAGED_FILES=$(git diff --staged --name-only)
if [[ -z "$STAGED_FILES" ]]; then
  echo "WARNING: No changes to commit. Task refs may already be up to date."
  echo "Check EC report to see if violations are due to other issues."
  echo ""
  # Clean up empty fix branch
  FIX_BRANCH_FULL=$(git rev-parse --abbrev-ref HEAD)
  ORIGINAL_REF=$(cat /tmp/konflux-original-ref.txt 2>/dev/null || echo "main")
  git checkout "$ORIGINAL_REF" 2>/dev/null
  git branch -D "$FIX_BRANCH_FULL" 2>/dev/null
  echo "Deleted empty fix branch: $FIX_BRANCH_FULL"
  exit 0
fi

if ! echo "$STAGED_FILES" | grep -q "^.tekton/"; then
  echo "WARNING: Staged changes include files outside .tekton/ directory"
  echo "This is unexpected. Review changes carefully."
  echo ""
fi

# Create commit with standard message
git commit -s -m "Update Tekton task refs to latest versions"

echo "Commit created successfully"
echo ""
```

---

## Step 7: Generate PR Commands

Extract variables and generate PR command for user to execute.

```bash
# Load BASE_BRANCH from Step 1 (single source of truth)
BASE_BRANCH=$(cat /tmp/konflux-base-branch.txt 2>/dev/null)

echo "=== Pull Request Command ==="
echo ""

# Extract variables
CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD)

# Count commits (guard against empty BASE_BRANCH)
if [[ -n "$BASE_BRANCH" ]]; then
  COMMIT_COUNT=$(git log "origin/${BASE_BRANCH}"..HEAD --oneline 2>/dev/null | wc -l)
else
  COMMIT_COUNT=0
fi

FORK_REMOTE=$(git remote -v | awk '!/submariner-io/ && /\(push\)/ { print $1; exit }')
# Extract GitHub username from fork URL (handles both SSH and HTTPS formats)
FORK_USER=$(git remote get-url "${FORK_REMOTE}" 2>/dev/null | sed -E 's#.*github.com[:/]+([^/]+)/.*#\1#')

if [[ -z "$FORK_REMOTE" ]] || [[ -z "$FORK_USER" ]]; then
  REPO_NAME=$(basename "$(pwd)")
  echo "WARNING: Could not detect fork remote. You may need to add your fork as a remote."
  echo "Example: git remote add fork git@github.com:YOUR_USERNAME/${REPO_NAME}.git"
  echo ""
  FORK_REMOTE="<YOUR_FORK_REMOTE>"
  FORK_USER="<YOUR_GITHUB_USERNAME>"
fi

# Generate PR body (use first line of commit message for single commit)
if [[ "$COMMIT_COUNT" -eq 1 ]]; then
  PR_BODY=$(git log -1 --format=%B | head -1)
else
  PR_BODY="See commit messages for details."
fi

# Save fix branch name for Step 8 (user might switch branches before verification)
echo "$CURRENT_BRANCH" > /tmp/konflux-fix-branch.txt

# Display PR command (don't execute due to SSH auth requirements)
echo "Copy and run the following command to create the pull request:"
echo ""
echo "git push $FORK_REMOTE $CURRENT_BRANCH && \\"
echo "gh pr create \\"
echo "  --title \"Fix Konflux CI failures in $BASE_BRANCH\" \\"
echo "  --body \"$PR_BODY\" \\"
echo "  --base \"$BASE_BRANCH\" \\"
echo "  --head \"$FORK_USER:$CURRENT_BRANCH\" \\"
echo "  --assignee \"@me\""
echo ""
```

---

## Step 8: Verification (Optional)

After PR is created, poll for new snapshot and verify fix effectiveness.

```bash
echo "=== Verification (Optional) ==="
echo ""
echo "After creating the PR, you can verify the fix by checking the new build."
echo ""
read -p "Have you created the PR? [y/N] " -n 1 -r
echo

if ! [[ $REPLY =~ ^[Yy]$ ]]; then
  echo "Verification skipped. Run /konflux-ci-fix again later to verify."
  exit 0
fi

# Load from Step 1 and Step 7 (in case user switched branches)
BASE_BRANCH=$(cat /tmp/konflux-base-branch.txt 2>/dev/null)
CURRENT_BRANCH=$(cat /tmp/konflux-fix-branch.txt 2>/dev/null)

# Fallback if /tmp cleared (rare)
if [[ -z "$CURRENT_BRANCH" ]]; then
  CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD)
fi

# Get PR number
PR_NUMBER=$(gh pr list --head "$CURRENT_BRANCH" --base "$BASE_BRANCH" \
  --json number --jq '.[0].number' 2>/dev/null)

if [[ -z "$PR_NUMBER" ]]; then
  echo "ERROR: Could not find PR for branch $CURRENT_BRANCH"
  echo "Make sure you've created the PR first."
  exit 1
fi

echo "Checking PR #$PR_NUMBER"
echo ""

# Poll for new snapshot (max 10 minutes, 30-second intervals)
MAX_ATTEMPTS=20
ATTEMPT=0
SNAPSHOT=""

echo "Waiting for new snapshot (this may take a few minutes)..."
while [[ $ATTEMPT -lt $MAX_ATTEMPTS ]]; do
  oc get snapshots -n submariner-tenant \
    -l "pac.test.appstudio.openshift.io/pull-request=${PR_NUMBER}" \
    --sort-by=.metadata.creationTimestamp \
    -o json > /tmp/snapshots-verify.json 2>/dev/null

  SNAPSHOT=$(jq -r '.items[-1].metadata.name' /tmp/snapshots-verify.json 2>/dev/null)

  if [[ -n "$SNAPSHOT" ]] && [[ "$SNAPSHOT" != "null" ]]; then
    # Check if build is complete
    OVERALL_STATUS=$(oc get snapshot "$SNAPSHOT" -n submariner-tenant \
      -o jsonpath='{.status.conditions[?(@.type=="AppStudioTestSucceeded")].status}' 2>/dev/null)

    if [[ "$OVERALL_STATUS" == "True" ]] || [[ "$OVERALL_STATUS" == "False" ]]; then
      echo "Build complete!"
      break
    fi
  fi

  ATTEMPT=$((ATTEMPT + 1))
  echo "  Attempt $ATTEMPT/$MAX_ATTEMPTS - waiting 30s..."
  sleep 30
done

if [[ -z "$SNAPSHOT" ]] || [[ "$SNAPSHOT" == "null" ]]; then
  echo ""
  echo "No snapshot found after $((MAX_ATTEMPTS * 30)) seconds."
  echo "Build may not have started yet. Try again later."
  echo ""
  echo "If build doesn't start automatically, you may need to trigger a retest:"
  echo "  /retest branch:$BASE_BRANCH"
  echo "(Comment this on the merge commit in the PR)"
  exit 0
fi

# Display new snapshot info
echo ""
echo "New snapshot: $SNAPSHOT"
echo "Status: $OVERALL_STATUS"

# Identify which component triggered this build
BUILD_LOGS=$(oc get snapshot "$SNAPSHOT" -n submariner-tenant \
  -o jsonpath='{.metadata.annotations.pac\.test\.appstudio\.openshift\.io/log-url}' 2>/dev/null)
COMPONENT=$(echo "$BUILD_LOGS" | grep -oP '(?<=/pipelinerun/)[^/]+-on-(pull-request|push)' | sed 's/-on-.*//' 2>/dev/null)
if [[ -n "$COMPONENT" ]]; then
  echo "Component built: $COMPONENT"
fi
echo ""

# Get test logs URL
oc get snapshot "$SNAPSHOT" -n submariner-tenant \
  -o jsonpath='{.metadata.annotations.test\.appstudio\.openshift\.io/status}' \
  > /tmp/test-status-verify.json 2>/dev/null

TEST_PLR=$(jq -r '.[].testPipelineRunName' /tmp/test-status-verify.json 2>/dev/null)
echo "Test logs: https://konflux-ui.apps.kflux-prd-rh02.0fk9.p1.openshiftapps.com/ns/submariner-tenant/pipelinerun/$TEST_PLR/logs"
echo ""

# Prompt for new EC log
echo "To verify the fix:"
echo "  1. Download the new EC log from the test logs URL above"
echo "  2. Save to ~/Downloads/"
echo ""
read -p "Press Enter after downloading the new EC log..."
echo ""

# Analyze new EC log
NEW_LOG_FILE=$(ls -t ~/Downloads/submariner-enterprise-*.log 2>/dev/null | head -1)
if [[ -z "$NEW_LOG_FILE" ]]; then
  echo "WARNING: No new EC log found. Skipping comparison."
  exit 0
fi

echo "Using new EC log: $NEW_LOG_FILE"

# Extract new report
sed -n '/^[[:space:]]*Success: /,/^----- DEBUG OUTPUT -----/p' "$NEW_LOG_FILE" > /tmp/ec-report-new-full.txt
head -n -1 /tmp/ec-report-new-full.txt > /tmp/ec-report-new.txt

echo ""
echo "=== Verification Results ==="
echo ""

# Overall result
echo "New EC status:"
head -3 /tmp/ec-report-new.txt
echo ""

# Compare violation counts per component
echo "Component violation comparison (before → after):"
# Use git ls-tree to handle case where we might not be on fix branch
for component in $(git ls-tree --name-only "origin/$BASE_BRANCH" .tekton/ 2>/dev/null | \
  grep -- '-pull-request\.yaml$' | \
  sed 's|.tekton/\(.*\)-pull-request\.yaml|\1|'); do
  BEFORE=$(grep -A 2 "Name: ${component}\$" /tmp/konflux-ec-report-before.txt 2>/dev/null | grep -c "Violation" || echo "0")
  AFTER=$(grep -A 2 "Name: ${component}\$" /tmp/ec-report-new.txt 2>/dev/null | grep -c "Violation" || echo "0")

  if [[ $AFTER -lt $BEFORE ]]; then
    echo "  $component: $BEFORE → $AFTER ✓ (improved)"
  elif [[ $AFTER -eq $BEFORE ]] && [[ $AFTER -eq 0 ]]; then
    echo "  $component: $BEFORE → $AFTER (clean)"
  elif [[ $AFTER -eq $BEFORE ]]; then
    echo "  $component: $BEFORE → $AFTER (unchanged)"
  else
    echo "  $component: $BEFORE → $AFTER ✗ (worse)"
  fi
done
echo ""

echo "Verification complete!"
```

---

## Summary (Return Value)

When complete, provide a summary including:

1. **Repository**: Path to repository (if not current directory)
2. **Branch**: Fix branch name and base branch
3. **Target**: PR number or branch that was diagnosed
4. **Existing Bot PRs**: List any bot PRs found (if user chose to continue)
5. **Diagnostic Results**:
   - Snapshot name
   - EC status (Pass/Fail)
   - Failing tasks identified
6. **Tasks Updated**: List of tasks updated with version changes (or note if only SHAs updated)
7. **PR Command**: The complete command to create the pull request
8. **Verification Results** (if completed):
   - New snapshot name
   - Component built (which component triggered this snapshot)
   - New EC status
   - Component violation comparison (before → after)
   - Note: Other repo components may still show violations if they haven't rebuilt yet from this PR
9. **Status**: Success, partial success, or blocked
10. **Warnings**: Any warnings (e.g., auth issues, etc.)

Example summary:

```text
## Konflux CI Fix Complete: release-0.21

**Repository:** ../submariner-operator
**Branch:** fix-0.21-konflux-2026-02-10
**Target:** PR #1234
**Status:** Success

### Existing Bot PRs
- #3528: Red Hat Konflux update submariner-operator-0-21 (user chose to continue)

### Diagnostic Results
- Snapshot: submariner-0-21-abc123-on-pull-request-xyz
- EC Status: Failed
- Failing Tasks: buildah-remote-oci-ta, prefetch-dependencies-oci-ta

### Tasks Updated
- buildah-remote-oci-ta: 0.4 → 0.6
- prefetch-dependencies-oci-ta: 0.2 → 0.3
- git-clone-oci-ta: 0.1 → 0.1 (SHA only)

### PR Command
git push fork fix-0.21-konflux-2026-02-10 && \
gh pr create \
  --title "Fix Konflux CI failures in release-0.21" \
  --body "Update Tekton task refs to latest versions" \
  --base "release-0.21" \
  --head "dfarrell07:fix-0.21-konflux-2026-02-10" \
  --assignee "@me"

### Verification
- New snapshot: submariner-0-21-def456-on-pull-request-xyz
- Component built: submariner-operator-0-21
- New EC status: Passed
- Component violations:
  - submariner-operator-0-21: 12 → 0 ✓ (improved)
  - submariner-bundle-0-21: 3 → 3 (unchanged - not rebuilt in this PR)
```

---

## Common Issues

| Issue | Solution |
| ----- | -------- |
| No .tekton directory | .tekton files must exist on target branch (e.g., release-0.22), not current branch |
| No snapshots found | Check target (PR/branch) exists and has Konflux builds; verify branch name format |
| Auth failures | Run `gh auth login` or `oc login --web https://api.kflux-prd-rh02.0fk9.p1.openshiftapps.com:6443/` |
| EC log not found | Download manually from Konflux UI test logs; save to ~/Downloads/ |
| Pipeline patcher checksum fails | Security issue - do not proceed; report to team |
| Violations persist after fix | Check EC report for other error types (not just outdated tasks); may need manual fixes |
| Build doesn't start | Comment `/retest branch:release-0.X` on merge commit in PR |
| No changes to commit | Task versions already up to date; check if violations are from other issues |
