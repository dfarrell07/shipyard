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
