# Attic server

## Changelog

- Every fix or feature commit also adds a line to `CHANGELOG.md` under `## [Unreleased]`
  (Added, Changed, Fixed or Removed), written for people running Attic. Docs-only, test-only
  and CI-only changes may skip it unless they change what someone running Attic does.
- To release, use the `release` skill (`.claude/skills/release`), which follows "Releasing"
  in `docs/development.md`: rename Unreleased to the version
  and date, commit `Release X.Y.Z`, push, then run `server.yml` with that version. The
  workflow refuses a version with no changelog section, and puts the section in the
  annotated `vX.Y.Z` tag and its GitHub release.
