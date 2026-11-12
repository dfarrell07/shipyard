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
