---
name: release
description: Release a new version of the Attic server. Brings CHANGELOG.md up to date, renames Unreleased to the new version, commits and pushes "Release X.Y.Z", starts the Test and Publish workflow on GitHub, and follows it until the image is published and GitHub has made the annotated vX.Y.Z tag and release with the changelog's notes. Use when asked to release, ship, cut or publish a version, make a new build or bump the version.
---

# Release the Attic server

GitHub tags the release, not you. Tests run once per commit, when it's pushed to `main`.
Releasing with `.github/workflows/server.yml` doesn't test again: it checks the version, checks
that the release commit's push run passed (waiting for it if it's still running), builds and
publishes `ghcr.io/anthonycastelli/attic`, and only once that succeeds does it create the annotated
`vX.Y.Z` tag (its message is the version's CHANGELOG.md section) and the GitHub release. Never
push a `v` tag by hand: a failed build must leave no tag, so the same version can run again.

Other sessions work in this checkout too. Stage only the files named here, never `git add -A`.

## 1. Check the starting point

```bash
git fetch origin --tags
git status -sb
git describe --tags --abbrev=0        # the last release, e.g. v0.1.6
```

Be on `main`, level with `origin/main` (pull with `--rebase` if behind). Other sessions'
uncommitted files are fine to leave; anything of this release must already be committed and
pushed, because the workflow builds what is on GitHub.

Then make sure `origin/main` passes its tests before writing a release on top of it. Every
push to main runs them on Linux; look at that run:

```bash
gh run list -R anthonycastelli/attic-server -w server.yml -e push -c "$(git rev-parse origin/main)" \
  --json databaseId,status,conclusion,url
```

- `success`: go on.
- Still running: wait for it (`gh run watch <id> -R anthonycastelli/attic-server --exit-status`).
- `failure`: don't release. Read `gh run view <id> --log-failed`, fix it in a normal commit,
  check the fix with `Tools/linux-test.sh` (the same Linux image, locally in Docker), push,
  and wait for that push's run to pass.
- No run: push something to main so it gets one (the release refuses a commit without a
  passing push run).

A macOS `swift build` or `swift test` is not enough: Linux's compiler picks other Vapor
overloads, lacks some Darwin calls and gives up on long expressions sooner. Every release
before 0.1.7 that failed its first run failed for one of those reasons.

## 2. Bring the changelog up to date

```bash
git log --reverse --format='%h %s%n%b' "$(git describe --tags --abbrev=0)"..origin/main
```

Compare those commits with `## [Unreleased]` in CHANGELOG.md. Add a line for any fix or
feature that's missing, under Added, Changed, Fixed or Removed, written for someone running
Attic (what they'll notice, not which file moved). Docs-, test- and CI-only commits can be
left out unless they change what an admin does. Drop empty headings. If there is nothing
user-facing since the last tag, say so and stop instead of releasing.

## 3. Pick the version

Use the version the user gave. Otherwise bump the patch of the last tag (0.1.6 → 0.1.7);
suggest a minor bump when Unreleased breaks something for existing installs or the apps, and
ask before a major one. The version must be new (`git rev-parse -q --verify refs/tags/vX.Y.Z`
prints nothing).

## 4. Write the release into the changelog

In CHANGELOG.md:

- Rename `## [Unreleased]` to `## [X.Y.Z] - YYYY-MM-DD` (today) and put a new empty
  `## [Unreleased]` above it.
- At the bottom, point `[Unreleased]` at `compare/vX.Y.Z...HEAD` and add
  `[X.Y.Z]: https://github.com/anthonycastelli/attic-server/compare/vPREV...vX.Y.Z`.

Show the user the new section before going on.

## 5. Commit and push

```bash
git add CHANGELOG.md
git commit -m "Release X.Y.Z"
git push origin main
```

## 6. Start the build

```bash
gh workflow run server.yml -R anthonycastelli/attic-server -f version=X.Y.Z
sleep 5
gh run list -R anthonycastelli/attic-server -w server.yml -L 1 --json databaseId,headSha,status,url
```

Start it right after the push: its first job waits for the release commit's own push run to
pass, and stops the release if it fails. Check the run's `headSha` is the release commit
(`git rev-parse HEAD`), and give the user its URL. Then follow it in the background, since a
cold build takes 20 minutes or more:

```bash
gh run watch <run-id> -R anthonycastelli/attic-server --exit-status --interval 60
```

## 7. Finish

When the run succeeds, confirm what GitHub made:

```bash
git fetch origin --tags --force
git tag -n99 vX.Y.Z | head -20
gh release view vX.Y.Z -R anthonycastelli/attic-server --json url,name
```

Report the release URL and the image tag `ghcr.io/anthonycastelli/attic:X.Y.Z`. Upgrading a
NAS is the user's call (docs/upgrade.md); don't do it unasked.

If the run fails, nothing is tagged. Read `gh run view <run-id> --log-failed`, explain the
failure, and fix it in a normal commit, checked with `Tools/linux-test.sh` before pushing
so the rerun doesn't fail on the next Linux error (add its Fixed line under the X.Y.Z section if it
changes behavior, not under Unreleased). Push, then run the workflow again with the same
version; it releases the new commit once that commit's push run passes. Don't push a change to `.github/workflows/` while a release runs. GitHub won't let the
workflow's token tag a commit whose workflow files differ from `main`'s, so it fails at the
last step with "Resource not accessible by integration (HTTP 403)" after the images are
already pushed. If that happens, run the workflow again with the same version, so it
releases `main`'s current commit once that commit's push tests have passed.

If it failed at "Check the version", the changelog section or the version is wrong:
fix that rather than picking another number.
