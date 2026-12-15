# Attic server

## Linux

The server ships as a Linux image, and Linux's Swift fails code that builds on the Mac:
Vapor resolves other overloads (`req.view.render(...).encodeResponse(for:)` needs a
`let response: Response` annotation, or it picks the `EventLoopFuture` one), Darwin-only
calls like `lremovexattr` don't exist, and long `+` chains of arrays or strings time out the
type checker (build them with `+=` a piece at a time).

- Before pushing Swift changes, run `Tools/linux-test.sh --build` (or with no argument to
  run the tests too). It uses CI's `swift:6.2-noble` image in Docker.
- Every push to `main` runs the tests on Linux in `server.yml`. That's the only place they
  run in CI: a release checks its commit's push run passed instead of testing again, and
  refuses one that failed. If a push run fails, fix it before anything else lands.

## Changelog

- Every fix or feature commit also adds a line to `CHANGELOG.md` under `## [Unreleased]`
  (Added, Changed, Fixed or Removed), written for people running Attic. Docs-only, test-only
  and CI-only changes may skip it unless they change what someone running Attic does.
- To release, use the `release` skill (`.claude/skills/release`), which follows "Releasing"
  in `docs/development.md`: rename Unreleased to the version
  and date, commit `Release X.Y.Z`, push, then run `server.yml` with that version. The
  workflow refuses a version with no changelog section, and puts the section in the
  annotated `vX.Y.Z` tag and its GitHub release.

## Web app

- The browser UI is the React app in `web/` (see `web/README.md`). Swift is only the API:
  no HTML in Swift beyond the SPA's `index.html` and its link-preview head tags.
- Endpoints only the web needs go under `/api/v1/web` in `Sources/AtticServer/WebAPI/`.
- Before pushing web changes, run `npm run build` in `web/` (it type-checks first).
