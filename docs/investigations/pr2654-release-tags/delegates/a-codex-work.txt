VERDICT: EQUIVALENT-WITH-CAVEATS

The selectors agree for the normal automated release process. A tag is not, however, an unconditional substitute for GitHub release status.

1. Tag creation and artifact availability

Merging a release-stage YAML triggers “make do-release” (releases/.github/workflows/release.yml:5, releases/.github/workflows/release.yml:32).

Deployment images are promoted in earlier stages: cloud-prepare, lighthouse and submariner during “projects,” then submariner-operator during “installers” (releases/scripts/lib/utils:6, releases/scripts/do-release.sh:244, releases/scripts/do-release.sh:256). Image copying precedes each component’s GitHub release and aborts that component’s release if copying fails (releases/scripts/do-release.sh:53). Promotion uses “skopeo copy --all”; initial GA releases reuse the preceding RC images (releases/scripts/do-release.sh:147).

The releases-repo tag comes from the final stage’s “gh release create,” targeting the release-stage commit. Before invoking it, the script builds cross-platform subctl binaries and supplies them as release assets (releases/scripts/do-release.sh:271, releases/scripts/subctl.sh:49).

With assets, gh creates a temporary draft, uploads assets, then publishes ([cli/cli/pkg/cmd/release/create/create.go:463–521](https://github.com/cli/cli/blob/trunk/pkg/cmd/release/create/create.go#L463)). For a previously nonexistent tag, GitHub creates the tag upon publication, not draft creation ([googleapis/release-please/docs/cli.md:238–240](https://github.com/googleapis/release-please/blob/main/docs/cli.md#L238)). Thus the normal releases-repo tag appears after binary upload and deployment-image promotion.

2. Stable-looking tags with draft, prerelease or absent releases

The current producer sets prerelease=true precisely when the version has a suffix; otherwise false (releases/scripts/do-release.sh:24–36). This includes milestone suffixes, not just RCs.

But Git permits someone to push vX.Y.Z independently, then create a draft or prerelease referencing it. Deleting a published release can also leave its tag behind; tag deletion is a separate option ([cli/cli/pkg/cmd/release/delete/delete.go:58,89–111](https://github.com/cli/cli/blob/trunk/pkg/cmd/release/delete/delete.go#L58)). Those cases make the selectors differ.

Local history supports the normal convention: all 162 tags are lightweight; all 77 exact stable tags contain their corresponding YAML at status “released,” with no pre-release:true. For example, v0.24.1 points to 9dea128 (releases/releases/v0.24.1.yaml:2–5). That audits recorded intent, not live GitHub flags or registry availability.

3. Ref parsing

Annotated tags are harmless: the ordinary ref yields vX.Y.Z and passes; its peeled ref yields vX.Y.Z^{} and fails the anchored regex.

There is another parsing caveat: refs/tags/test/v0.24.2 becomes v0.24.2 and passes, despite being a different tag name. No namespaced tags exist in the local clone. Branch and pull-request refs are excluded by --tags (d7e31e9d:scripts/shared/resolve-upgrade-baseline.sh:34–39).

4. Release window and CI impact

There is no normal tag-first, binaries-still-uploading window for a new tag. Both selectors become eligible at publication; possible Git/API propagation differences do not establish an artifact-production gap.

A manually pre-created tag would create that unsafe window: CI could select it before public binaries exist, whereas the API retains the previous published stable release. CI downloads that exact baseline and uses published images (Makefile.inc:204–207; scripts/shared/get-subctl.sh:15–16).

Also, the final per-project sweep runs after releases-repo publication, so neither selector proves the entire release workflow has finished (releases/scripts/do-release.sh:275–277). Tag selection is reasonable under the existing release conventions, but the claim of unconditional semantic equivalence is too strong.