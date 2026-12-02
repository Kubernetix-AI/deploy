# Releasing the Action

Workflows use this Action by a tag: `@v1` (the major tag, which moves) or `@v1.2.3` (a release
tag, which never moves), or by a commit SHA. A release of the Action is a commit on `main` that
pins one kx version, plus its tags. `scripts/publish-action.sh` does the whole release.

## Versions

- A release tag `vX.Y.Z` is created once and **never moved, deleted or reused**: people pin
  it, and some pin the commit it points at.
- The major tag `vX` points at the newest stable `vX.Y.Z`. It moves forward with each release
  and moves backwards only for a rollback (below).
- By default the Action's version is the kx version it pins: Action `v1.2.0` runs kx 1.2.0.
  When the Action changes but kx doesn't (for example a fix in `install-kx.sh`), release it with
  the next patch version and the same kx: `--action-version 1.2.1 1.2.0`.
- A change that could break a workflow that works with `@v1` today (removing or renaming an
  input or output, changing a default in a way that changes what deploys) needs a new major
  version, `v2`. Leave `v1` where it is.
- Release candidates (`vX.Y.Z-rc.N`) get their own tag and never move the major tag.

## Before the first release

Do these once, after the repository is made public and before the first tag (the kx
repository's `docs/RELEASING.md` has the full list, including the organization's two-factor
requirement):

1. **Apply the rulesets** in `.github/rulesets/` (see [Protecting tags and main](#protecting-tags-and-main)).
2. **Turn on private vulnerability reporting** (Settings → Code security → Private
   vulnerability reporting). `SECURITY.md` and the Action's error messages link to it.

## The e2e gate

The [E2E workflow](../.github/workflows/e2e.yml) deploys the app `kx-ci-e2e-action`
(organization `e2e-gi42`; the variables `KX_E2E_APP` and `KX_E2E_ORG`) with this Action on the
real Kubernetix, and checks the Action's outputs (`url`, `deployment-id`, `version`, `image`)
and that the URL answers 200 with what was deployed. It runs on pull requests from this
repository's own branches that aren't drafts (not forks or Dependabot, which get no secrets),
and by hand, which every release does first ([Releasing](#releasing)). It doesn't run on pushes
to `main`, to save deploys. The secret `KX_E2E_TOKEN` is an API token limited to that app; each run shows when
it ends and warns from 14 days before. The kx repository's `docs/RELEASING.md`, "The e2e
tokens", says how a person rotates it.

The Action deploys two ways, and each needs a workflow run of its own: kx gives every deploy in
one GitHub Actions run the same idempotency key (a second deploy only reports the first), and
never deploys from a `pull_request` run. So the run started by the pull request or by hand (job
"E2E (build and image paths)") starts two `workflow_dispatch` runs of the same workflow on the
same branch, one after the other, checks that they test the same commit, and passes only if
both pass:

- **build**: the Action builds a small Dockerfile written into the workspace. When the Action's
  kx has them (1.2.0 or later), it pushes to the repository `<app>-repository` (the `repository`
  input) and the commit carries a version tag, `v99999.0.0-e2e.<request>.<attempt>`, made in the
  run's checkout and never pushed. Its major version outranks any release tag on the commit, which
  the Action fetches from origin (the post-publish smoke runs on a release commit), and the run
  attempt gives a re-run a tag of its own (kx never moves a version tag). The `image` output must
  be in that repository, and once the build run has completed, the E2E job reads kx's Pushed line
  in its deploy job's log, which must name the image there under that version (the Action's
  outputs don't hold tags, and GitHub serves a job's log only once its whole run has completed).
  GitHub can take a while to serve a completed run's logs, so it tries the job's log and the run's
  log archive for up to 5 minutes, and fails, with GitHub's last answer, when it can't read either.
  With an older kx, a notice says the build path checks neither, and the E2E job shows SKIP;
- **image**: the Action deploys an image that's already pushed (`image:`), the image the app
  was made with.

Neither changes the app's variables or replicas; each run ends by showing what's live. The
runs wait for each other in the concurrency group `kx-e2e-platform`. GitHub keeps one run
waiting and cancels an older waiting one; the E2E job starts a cancelled run again. The kx
repository's e2e deploys an app of its own, `kx-ci-e2e`, so the two never share one. Both
count against `e2e-gi42`'s 50 deploys a day; an Action e2e deploys twice, and each run says how many are
left.

To run it by hand: `gh workflow run e2e.yml --repo Kubernetix-AI/deploy --ref main`. With
`-f action-ref=v1.2.0` it is the **post-publish smoke**: the two runs deploy with the published
release `v1.2.0` of the Action, checked out from its tag, instead of the commit's own code.

## Releasing

Do this after the kx release is published and verified (see the kx repository's
`docs/RELEASING.md`). The order matters: `v1` moves only after the new release has deployed
for real, so workflows on `@v1` never get a release no e2e run has used.

The README describes the `repository` input and version tags, which need kx 1.2.0. Release the
`main` that has them only together with a pin of kx 1.2.0 or later, so that `@v1` users never
read about features their kx doesn't have.

1. **E2E is green on `main`.** Run the E2E workflow on `main`'s newest commit, the one you
   release from, and wait for it to pass (it doesn't run on pushes to `main` by itself). After a
   Dependabot merge, which starts no workflows, run CI too:

   ```sh
   gh workflow run e2e.yml --repo Kubernetix-AI/deploy --ref main
   gh workflow run ci.yml --repo Kubernetix-AI/deploy --ref main     # after a Dependabot merge
   gh run list --repo Kubernetix-AI/deploy --workflow e2e.yml --branch main --limit 3
   ```

2. Start from a clean, up-to-date `main` in a clone of this repository, as a repository admin
   (the push goes straight to `main`, which only admins may do) with two-factor authentication
   and `gh` signed in (it verifies the kx attestations):

   ```sh
   git switch main && git pull --ff-only
   ```

3. **Dry run.** It downloads the kx release's `checksums.txt` and six archives, checks that
   `checksums.txt` lists exactly the six archives and that each matches, verifies every file's
   build provenance with `gh attestation verify` (built by
   `Kubernetix-AI/kx/.github/workflows/release.yml` from tag `v1.2.0`, on a GitHub-hosted
   runner), then shows the new `checksums/1.2.0.txt`, the change to the default `kx-version`
   in `action.yml` and `README.md`, and the tag it would create. It changes nothing.

   ```sh
   scripts/publish-action.sh 1.2.0
   ```

4. **Publish the exact version.** The same checks, then it writes `checksums/1.2.0.txt`, makes
   1.2.0 the default, commits "chore(release): pin kx 1.2.0" on `main`, creates the annotated
   tag `v1.2.0`, and pushes `main` and `v1.2.0` in one atomic push. It doesn't move `v1`:
   workflows on `@v1` keep the previous release for now.

   ```sh
   scripts/publish-action.sh --push 1.2.0
   ```

   `--commit` does everything except the push, if you'd like to look first; it prints the push
   command to run afterwards.

   `--skip-attestations` and the `KX_RELEASE_DIR` test setting work only for dry runs and for
   a clone whose `origin` is a local folder (the script's tests). With a real `origin`,
   `--commit` and `--push` always verify the release files and their provenance.

5. **Wait for CI on the release commit.** The push to `main` started it. Its "Install every
   pinned kx" job downloads and verifies every pinned version, on x64 and ARM64, and must pass.
   (E2E doesn't run again here: the next step deploys with the release itself.)

   ```sh
   gh run list --repo Kubernetix-AI/deploy --branch main --limit 6
   ```

6. **Run the post-publish smoke against `v1.2.0`** and wait for it to pass. Its build and image
   runs deploy with the Action checked out from the tag `v1.2.0`, the code that
   `uses: Kubernetix-AI/deploy@v1.2.0` runs:

   ```sh
   gh workflow run e2e.yml --repo Kubernetix-AI/deploy --ref main -f action-ref=v1.2.0
   gh run list --repo Kubernetix-AI/deploy --workflow e2e.yml --limit 3   # "Post-publish smoke of Kubernetix-AI/deploy@v1.2.0"
   gh run watch <run ID> --repo Kubernetix-AI/deploy --exit-status
   ```

7. **Move `v1`**, only now. A dry run first, then `--push`, which moves `v1` to `v1.2.0` on
   origin:

   ```sh
   scripts/publish-action.sh --move-major 1.2.0
   scripts/publish-action.sh --move-major --push 1.2.0
   ```

   It refuses unless a "Post-publish smoke of Kubernetix-AI/deploy@v1.2.0" run has passed,
   `v1.2.0` is on origin's `main`, and it is the newest stable `v1.x.y`. Workflows on `@v1` use
   it from their next run. If the smoke fails, leave `v1` where it is: only workflows pinned to
   `v1.2.0` itself use it. Fix the problem and release the next patch (see [Rollback](#rollback)).
8. **Check it.** Run a workflow that uses `Kubernetix-AI/deploy@v1` in a scratch repository and
   confirm the log says "Installed kx 1.2.0".
9. **Optional: GitHub Marketplace.** The script creates tags, not GitHub Releases. To list the
   Action on the Marketplace, draft a release from the new tag on the repository's Releases
   page and tick "Publish this Action to the GitHub Marketplace".

The script refuses to run from another branch or with uncommitted changes, refuses a tag that
already exists, and never rewrites a committed checksums file. Publishing never moves the major
tag; `--move-major` moves it forward, only to the newest stable release of that major and only
after its post-publish smoke passed. (Until December 2026, `--push` moved `v1` in the same push
as the release tag, before any workflow had run the release.)

`checksums/` files are written only by this script. Never edit them by hand, and never commit
a checksums file for a kx version that isn't released. The only other change ever made to
`checksums/` is deleting a file to withdraw a version (below).

## Release reminder and Dependabot

Every Monday the [Release reminder](../.github/workflows/release-reminder.yml) workflow opens an
issue labelled `release-reminder`, "Release deploy 1.2.3", when there are commits on `main`
since the newest release, or kx has a release newer than the one the Action pins, and CI passed
on `main`. It suggests a version using the rules in [Versions](#versions), lists the commits
and shows the `publish-action.sh` commands above. It updates the issue while it is open and
closes it once nothing is waiting. "URGENT:" in the title means a commit since the release
mentions a security fix (GHSA-, CVE-, "security"). The workflow never tags or releases
anything, and its version is a guess: check it against [Versions](#versions).

Dependabot's patch and minor updates are merged automatically once CI passes
([dependabot-auto-merge.yml](../.github/workflows/dependabot-auto-merge.yml)); major updates
wait for a person. GitHub doesn't start workflows for a merge that GitHub Actions makes, so
after one, CI hasn't run on `main`'s newest commit. Run it before releasing (the reminder says
when):

```sh
gh workflow run ci.yml --repo Kubernetix-AI/deploy --ref main
```

## Moving the major tag

`scripts/publish-action.sh --move-major` moves `vX` forward after the post-publish smoke
(see [Releasing](#releasing)). To move it by hand (only for a rollback, which moves it back):

```sh
git tag -f -a v1 -m "Kubernetix-AI/deploy 1.1.0 (rollback)" "v1.1.0^{commit}"
git push --force origin refs/tags/v1
```

## Rollback

If a release of the Action is bad, either because of the Action or the kx it pins, start here,
before anything is done to the kx release:

1. **Move `v1` back** to the previous good release tag, as above. Workflows on `@v1` use it on
   their next run. Release tags stay where they are.
2. **Then release a fix** as the next patch version. To go back to an older kx, publish it under
   a new Action version: `scripts/publish-action.sh --push --action-version 1.3.1 1.2.0`. Its
   checksums file is already committed and is reused as it is. As for any release, run its
   post-publish smoke, then move `v1` to it with `scripts/publish-action.sh --move-major --push 1.3.1`.
   The script refuses a kx older than 1.2.0, which the `repository` input and version tags need;
   to go back further, leave `v1` on an older release of the Action (step 1).

Never delete or move a `vX.Y.Z` tag.

## Withdrawing a kx version

Withdraw a kx version only when it must never be installed again, for example a harmful build
whose release files are going to be removed. Workflows on Action releases that pin it then stop
with "kx X is no longer available from GitHub" and are told to use a newer release of the Action.

1. Make sure `v1` and the default `kx-version` on `main` don't use it: roll back as above first.
2. Delete its checksums file in a commit of its own, through a pull request:
   `git rm checksums/1.2.3.txt`, committed as "chore(release): withdraw kx 1.2.3".
3. Publish a new Action version from `main` with the current good kx, so `v1` moves to a release
   without the withdrawn file:
   `scripts/publish-action.sh --push --action-version 1.2.5 1.2.2`, then its post-publish smoke
   and `scripts/publish-action.sh --move-major --push 1.2.5`.
4. Only then remove the kx release's files (the kx repository's `docs/RELEASING.md`,
   "Rollback").

## Protecting tags and main

Customers' workflows trust this repository's tags and `main`, so every member of the
Kubernetix-AI organization must use two-factor authentication, and three rulesets are kept as
code in `.github/rulesets/`:

- **Release tags**: only repository admins may create, move or delete `v*` tags. Admins bypass
  it, so `publish-action.sh` can create release tags and move `v1`.
- **main**: nobody can delete `main` or force-push to it. There is no bypass, and
  `publish-action.sh` only ever fast-forwards `main`.
- **main: pull requests**: changes reach `main` through a pull request with the "CI" check
  passing (reported by GitHub Actions). Repository admins bypass it, which is what lets
  `publish-action.sh --push` push its release commit straight to `main`.

Once the repository is public (GitHub's free plan enforces rulesets only on public
repositories), apply them as a repository admin with the kx repository's script, from a clone of
this repository next to a clone of kx (a dry run first, then `--apply`; run it again after
changing a file):

```sh
../kx/scripts/apply-rulesets.sh --repo Kubernetix-AI/deploy --dir .github/rulesets
../kx/scripts/apply-rulesets.sh --repo Kubernetix-AI/deploy --dir .github/rulesets --apply
```
