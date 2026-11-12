# PR #2654: release tags versus the Releases API

Investigation of skitt's 2026-10-21 review on
submariner-io/shipyard#2654, which asks whether the upgrade baseline
resolver can use `git ls-remote --tags` on submariner-io/releases instead
of the GitHub Releases API. His proposal is commit `d7e31e9d` on
`skitt/shipyard:check-remote-tags`, one commit on top of the PR head
`557bb997`.

Nothing has been posted to, pushed to or closed on the PR.

## Live data comparison (2026-11-11)

- `gh api --paginate repos/submariner-io/releases/releases`: 167
  releases (two API pages at `per_page=100`). Saved in
  `evidence/api.tsv` as tag, draft, prerelease.
- `git ls-remote --tags https://github.com/submariner-io/releases.git`:
  167 refs, all lightweight (no `^{}` peeled refs). Saved in
  `evidence/lsremote.txt`.
- Stable `vX.Y.Z` tags: the set from the API (draft and prerelease false)
  and the set from tags are identical. No draft releases are visible.
  Every prerelease has an `-mN`, `-rcN` or `-preN` suffix, so the
  existing `vX.Y.Z` regex already excludes them.

## Why the two sources agree

In submariner-io/releases, `scripts/do-release.sh:24-36` creates every
GitHub release with `gh release create`. It sets `--prerelease` exactly
when the version has a semver pre-release suffix. When assets are given,
gh creates a draft, uploads the subctl binaries and then publishes it.
GitHub creates a new tag only on publication. Images are promoted in
earlier stages. So under the normal process a `vX.Y.Z` tag means a
published, non-prerelease release with its binaries attached.

The tags can differ from the API only after manual intervention: a
`vX.Y.Z` tag pushed by hand, a release deleted while its tag is kept, or
a release flipped to prerelease. None of these happens today.

## Codex reviews (codex:work, independent)

- `delegates/a-codex-work.txt`: EQUIVALENT-WITH-CAVEATS. The caveats are
  the manual cases above.
- `delegates/b-codex-work.txt`: ADOPT-WITH-CHANGES.

Checked by hand:

- `awk -F/ '{print $NF}'` turns `refs/tags/archive/v0.22.99` into
  `v0.22.99`. This is a real bug, but no nested tags exist today.
- `git ls-remote --tags --refs <url>` works outside a repository, so the
  temporary `git init`, `pushd` and `remote add` are not needed.
- Under `set -e -o pipefail`, a failing `ls-remote` inside `tags=$(...)`
  aborts the script (exit 128). Errors still propagate.
- Neither `gh-actions/upgrade-e2e/action.yaml` nor
  `.github/workflows/upgrade-e2e.yml` passes a token. In CI the PR's
  paginated REST calls (2 pages today) are therefore unauthenticated and
  share the runner IP's limit of 60 requests per hour. skitt's
  robustness argument is real.

## Recommendation

Accept the suggestion. Take skitt's commit `d7e31e9d` (keep his
authorship) and add a follow-up commit that:

1. Drops the temporary repository and runs
   `git ls-remote --tags --refs https://github.com/submariner-io/releases.git`
   directly.
2. Strips only the `refs/tags/` prefix, not `$NF`, so nested tags are
   rejected by the anchored regex.
3. Restores bounded retries, which were lost with `curl --retry 3`.
4. Tightens the git stub in the tests: accept only the expected
   ls-remote call and fail on anything else. Add nested-tag and
   failure-after-partial-output cases.
5. Updates `release-notes/20261006-upgrade-baseline.md` ("API failures"
   becomes tag lookup failures). State the assumption that `vX.Y.Z`
   tags in releases mark published GA releases.

Keep: the exact `UPGRADE_BASELINE_VERSION` override (it covers the manual
edge cases), numeric ordering, the fallback for an unreleased minor, and
the jq dependency, which the resolver still uses.

## Implementation history (local only, not pushed)

On 2026-11-11 a first follow-up (`e2a5ef9e`, later `225bd830` and
`e558220d`) added retries, a strict git stub and many regression cases.
A whole-PR review then added `a92991c5`/`43f978c2`/`34a327fb`/`b458b850`
(Lighthouse requirement when service discovery is enabled, plus
verifier test tightening). On 2026-11-12 the user asked to keep the
update to what skitt's feedback needs. Both follow-ups were dropped;
the pre-slim tip is kept on the local branch
`backup/pr2654-before-slim` (`b458b850`).

## Final branch (`fix-upgrade-baseline`, worktree `.worktrees/issue-2635/shipyard`)

The PR will have five commits after a plain (fast-forward) push:

1. `8d321ed4` Select and verify upgrade baselines by release branch
   (Daniel Farrell, already on the PR)
2. `d69082dd` Cover baseline resolution and workload verification
   (Daniel Farrell, already on the PR)
3. `557bb997` Cover released CLI isolation and target image flags
   (Daniel Farrell, already on the PR)
4. `d7e31e9d` Find releases by checking remote tags (Stephen Kitt,
   unchanged from his `check-remote-tags` branch)
5. `82243bab` Simplify the remote tag lookup (Daniel Farrell): run
   ls-remote on the URL with no temporary repository, list only tag
   refs, strip only the `refs/tags/` prefix, fix the release-note
   sentence about API failures, and give the lookup failure test a
   valid tag (it had become vacuous when the pagination case was
   removed). The change is +9/-11 on top of skitt's commit.

## Whole-PR adversarial panels (codex:work)

Transcripts are in `panels/whole-pr-N`.

- Panel 1 (four reviewers): stale retry wording in a commit message; a
  Lighthouse race when service discovery is enabled; verifier test
  gaps; a stale PR description; original subjects of 51-53 characters
  (kept: gitlint allows 72 and passed CI, and rewording would need a
  force push); devel's deploy action (out of scope).
- Panels 2-4: further test gaps (baseline recipe arguments, namespace,
  timeouts, polling interval, literal tabs), then an explicit image
  version conflicting with locally preloaded component images.
- All of the above beyond the PR description were later dropped as out
  of scope. See "Deferred" below.
- Panel 5 (simplicity, scope and correctness, after slimming): the
  lookup failure test was vacuous, and the `api-error` marker name was
  stale. Both fixed in `82243bab`.
- Panel 6 (fresh simplicity, scope and correctness): all three CLEAN,
  with evidence. Live resolution gave devel v0.25.0, release-0.22
  v0.22.2, release-0.23 v0.23.4 and release-0.24 v0.24.2. Failures
  propagate, there are no API leftovers, and the release-note claim
  matches `do-release.sh`.

## Deferred (real, but outside skitt's feedback)

- `check-deployed-version.sh` decides from a single initial read
  whether Lighthouse is required. If the operator has not yet created
  the ServiceDiscovery resource, Lighthouse is not checked.
- Setting `SUBCTL_IMAGE_VERSION` together with locally preloaded
  operator or component images (`IMAGE_TAG=local`) sends conflicting
  `--version` flags. The only consumer (subctl#1944) does not do this.
- Mutation gaps in the verifier tests (rollouts per workload, per
  cluster, image tags, timeout budget).

The pre-slim fixes for these are on `backup/pr2654-before-slim`.

## PR description

The posted description still mentions pagination, draft/prerelease
filtering through the API and "API ... errors". It needs updating when
pushing.

## Pushed (2026-11-12)

A final panel trimmed the follow-up further. `--refs` was dropped (the
version regex already rejects peeled refs). skitt's `awk -F/` parsing
was kept, because the releases tooling only accepts plain semver
versions. A normal fast-forward push (`557bb997..62be7b35`) left the
PR with five commits: 8d321ed4, d69082dd, 557bb997, d7e31e9d (Stephen
Kitt) and 62be7b35 "Simplify the remote tag lookup" (+7/-11: no
temporary repository, release-note fix, valid tag for the lookup
failure test). CI started on 62be7b35.

On 2026-11-12 the follow-up message was reworded to mention the release-note
and test marker changes (tree unchanged), force-pushed with lease as
`3402b904`, and the PR description was updated to describe the tag lookup.
