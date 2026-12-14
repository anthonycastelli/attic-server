# Changelog

Every fix and feature in Attic's server, newest first. Each released version's section
becomes the notes on its `v` tag and GitHub release.

Entries go under **Unreleased** as they land, grouped as Added, Changed, Fixed or Removed.
At release time, Unreleased is renamed to the version and date (see
[Releasing](docs/development.md#releasing)).

## [Unreleased]

### Fixed

- "Never" works for link expiry. The longest a link can last now defaults to no limit
  instead of 365 days, and servers still on the old 365-day default move to no limit. A
  limit an admin set in **Server › Settings** stays.

## [0.1.7] - 2026-12-13

### Added

- Passkeys: add one from **Account › Passkeys**, then sign in with Face ID, Touch ID or
  a PIN on the web, from the two-factor code page, or in the Mac and iPhone apps. A passkey
  stands in for the authenticator code. It works at the https address it was added on.
- **Server › Settings** edits what the setup wizard chose after setup: the server's name
  and time zone, default storage per person, versions and trash, share links and their
  expiry, AI assistants and email. A new default storage can also move everyone still on
  the old one.
- Each person chooses how long their public links last (30, 60 or 90 days, or never,
  capped at the admin's longest allowed), in the apps and in a Links panel on the web
  Account page.
- The web sidebar shows total storage with a colored meter for everyone, including people
  without a quota: amber from 80% and red from 95%, with "Almost full" or "Full".

### Changed

- The admin section is called **Server**, and its pages moved from `/admin` to `/server`.
  Old `/admin` addresses redirect there, and the Cloudflare tunnel refuses both from the
  internet. The apps' API under `/api/v1/admin` is unchanged.
- The web front end is split into small modules and stylesheets, with each setup step in
  its own template. No build step.

### Fixed

- Pressing Return on the setup wizard's unlock step continues setup instead of starting a
  restore from another NAS.
- Audio and video players read a duration that loaded before their scripts ran.

## [0.1.6] - 2026-12-13

### Added

- **Admin › People** as full pages: a searchable list, an Add Person page with an invite
  link or password, an invite page with QR code, a page per person (profile, role, quota,
  devices, sign-in methods, activity, turn off or on) and a delete page.
- Invites open `/join/<code>` in any browser to choose a password and land signed in.

### Changed

- Every browser `prompt()`, `confirm()` and `alert()` in the web app is replaced by in-app
  dialogs and toasts.

### Fixed

- The invite and Join pages build on Linux.
- The CI Swift build cache survives to be saved.

## [0.1.5] - 2026-12-13

### Added

- An Appearance setting on the web.

### Changed

- Attic is licensed under the Functional Source License 1.1 (FSL-1.1-ALv2): each release
  becomes Apache 2.0 two years after it ships.
- The README is Attic's front page, with new Getting Started and Upgrade guides.
- The audio player's skip buttons are redrawn.
- CI builds each architecture on its own runner and caches Swift builds between runs.

### Removed

- The audio player's backdrop.

### Fixed

- Release tags are made through the API, so a workflow change no longer blocks the tag.

## [0.1.4] - 2026-12-13

### Added

- Move Attic to another NAS with a sealed move file and a file ID check.
- The audio player shows the waveform with a playhead and seeks anywhere on it.
- Share links show a picture and description in iMessage and other apps.

### Changed

- The upgrade script reads the release from `ATTIC_VERSION`, images carry the right
  version label, and older Attic images are removed once the new one is healthy.

### Fixed

- HTTP and HTTPS use separate session cookies, so one can't lock out the other.
- The waveform cache is written on Linux too.

## [0.1.3] - 2026-12-13

### Added

- A one-command install script that prints the setup address and token.
- A one-command upgrade script with backup and rollback.
- Admins can set up, change or turn off remote access after setup.

### Changed

- Setup moves to the HTTPS address and pages follow it there.
- The home address is plain HTTP for browsers; HTTPS stays for the apps.

### Fixed

- Submitting the same two-factor code twice keeps the same session.

## [0.1.2] - 2026-12-12

The first tagged release: the Vapor server, its web pages and admin console, the setup
wizard, the MCP endpoint for AI assistants, Google and Apple sign-in, share links on short
domains, Cloudflare tunnel and Tailscale remote access, Bonjour discovery, and the
multi-arch Docker image.

[Unreleased]: https://github.com/anthonycastelli/attic-server/compare/v0.1.7...HEAD
[0.1.7]: https://github.com/anthonycastelli/attic-server/compare/v0.1.6...v0.1.7
[0.1.6]: https://github.com/anthonycastelli/attic-server/compare/v0.1.5...v0.1.6
[0.1.5]: https://github.com/anthonycastelli/attic-server/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/anthonycastelli/attic-server/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/anthonycastelli/attic-server/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/anthonycastelli/attic-server/releases/tag/v0.1.2
