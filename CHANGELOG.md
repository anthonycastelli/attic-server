# Changelog

Every fix and feature in Attic's server, newest first. Each released version's section
becomes the notes on its `v` tag and GitHub release.

Entries go under **Unreleased** as they land, grouped as Added, Changed, Fixed or Removed.
At release time, Unreleased is renamed to the version and date (see
[Releasing](docs/development.md#releasing)).

## [Unreleased]

## [0.2.9] - 2026-12-29

### Changed

- The Server pages open at the public address too, for signed-in admins, instead of saying
  they open only on the home network. That covers Cloudflare Tunnel, your own proxy and
  Tailscale. A tunnel Attic made earlier gets the new rules when Attic starts, or with
  **Check Again** in Server › Network. If you use your own proxy and blocked `/server` and
  `/admin` there, remove that. Only first-run setup still needs the home network.
- Uploading a file whose name is already in the folder asks first: keep both, or replace it.

### Fixed

- The Mac and iPhone apps stay on the home network. The home address's certificate is renewed
  every week, and the apps then refused it and went through the public address, which made
  downloads slow. The server now shares the root certificate behind it (needs the next app
  release too).
- Files changed directly on the NAS: a folder Attic can't read for a moment, or a disk that
  isn't mounted, no longer makes its files look deleted. Uploads, moves, renames and restores
  never overwrite a file on the disk that Attic hadn't indexed yet, and changes in busy
  folders show up within 15 seconds.
- Uploads: sending the same content twice at once, losing the reply to a finished upload, or
  going over the storage limit with several uploads at a time are all handled. In the
  browser, uploads try again after a dropped connection, large files no longer run out of
  memory, and files added during an upload wait their turn.
- Trash and Rewind: something deleted before its folder stays its own item in the trash,
  a folder that stops being shared keeps its deleted files, and Rewind no longer trips over
  names used again since.
- Apps no longer miss a change that lands while they're syncing.
- `attic restore` works when the index is too damaged to open.
- Share links: a download limit holds when several people download at once, and link previews
  don't use one up. Leaving a shared folder, or deleting a person, turns off the links they
  made in it.
- Sign-in: too many tries at once no longer get past the limit on passwords, two-factor
  codes, link passwords and invites. After signing in you go on to the exact page or file
  you opened, and only ever to one on this Attic. When a session ends, the browser goes to
  sign-in instead of showing errors.
- Only the owner can get a new sign-in code for another admin, and an app or assistant with
  limited access can't change passwords, passkeys, devices or connected accounts.
- A mistyped Cloudflare token no longer takes down the tunnel that works. Going back to the
  Network or Storage step in setup shows what's saved, instead of turning the tunnel off or
  resetting the storage limit when saved again.
- In the browser: Copy works in dialogs on the plain-HTTP home address, selecting text past
  a dialog's edge doesn't close it, a replaced file shows its new content, and opening
  another folder never acts on the one before.

## [0.2.8] - 2026-12-21

### Changed

- Attic answers faster when several people use it at once: browsing, syncing and
  notifications now share all of the server's database connections (one per CPU core)
  instead of queueing on one. In a test with six people syncing at once, it handled about a
  third more requests a second, and the slowest requests took about a third less time.

### Fixed

- The apps, Finder and the signed-in web pages no longer fail with "Something went wrong on
  the server" after a 10-second wait while Attic scans folders, indexes text, empties the
  trash or runs its nightly jobs. A request that wrote in passing (an upload, or noting when
  a device was last seen) waited for that work while holding a connection to the index, and
  every request queued behind it timed out. Nightly cleanup, upload expiry and text indexing
  now use the background connection, and files are deleted from disk after the index is
  updated rather than while it's locked.

## [0.2.7] - 2026-12-20

### Added

- `upgrade.sh --docker-socket` shares Docker's socket with a container set up by `install.sh`,
  so Server › Update can install updates, without editing anything by hand.
  `--no-docker-socket` takes it away again. Server › Update shows that command when the socket
  isn't shared, next to the line for Docker Compose.

### Fixed

- Server › Update can install updates on a NAS: Docker there refused every request from Attic
  ("Docker has no container attic (400)"), because Attic left out a header Docker requires.
  Install 0.2.7 over SSH once; later updates can come from the web app.

## [0.2.6] - 2026-12-20

### Added

- Update notices: Attic checks GitHub for a new release when it starts and every six hours,
  and admins see a banner in the web app's sidebar when there is one. Server › Update shows
  the release notes, and installs the update in place when Docker's socket is shared with
  Attic (opt-in; it gives Attic control of Docker, see docs/upgrade.md). Without it, the page
  shows the command to run over SSH. `ATTIC_UPDATE_CHECK=off` turns the checks off.
- Activity shows the path of the folder or file each entry is about ("My Attic/Projects/Traps_01") under its text, in the web app and in the API for the apps.

## [0.2.5] - 2026-12-15

### Added

- Files and folders have a Move button in the file browser, with a folder picker.

### Changed

- The web pages are a new app that runs in the browser, built with React. They look the
  same and keep every address, but moving between pages no longer reloads the whole page.
  Adding a person and inviting someone open as sheets over the People list, and so do
  setting a password, a new sign-in link and deleting someone.
- A setup that was in progress when you upgrade asks for the setup token again.
- Assistants connecting over MCP now show their consent screen at `/oauth/consent`;
  `/oauth/authorize` sends them there.
- A share link's download that has no downloads left answers with a plain "gone" error
  instead of a page.

### Removed

- The server no longer draws web pages itself (Leaf). It serves the web app and the API,
  and still writes the preview tags that iMessage and Slack read from share links.

## [0.2.4] - 2026-12-15

### Fixed

- Downloads and file lookups no longer fail with a server error while the server scans a
  large folder. Requests and background work shared one database connection, so a long scan or nightly job
  made them queue, and after 10 seconds they failed ("couldn't connect" in Finder).
  Requests and background work now each have their own connection, and SQLite writes
  wait their turn instead of failing when two land at once.

## [0.2.3] - 2026-12-15

### Fixed

- Uploads and folder listings stay fast as the index grows. Looking up a name in a folder
  read the whole index, and every upload re-added up every file to update the space used;
  with a code project syncing, each upload waited behind the others. With 60,000 items an
  upload commit now takes less than half as long, and no longer slows down as files are
  added.
- Unexpected server errors show in the console's Recent Errors, with the request that hit
  them, not only in the container log.

## [0.2.2] - 2026-12-15

### Fixed

- Devices stay signed in when the reply to a sign-in renewal never reaches them (the Mac
  slept, the network dropped): the token they still hold works once more, until they use
  the new one. Before, they were signed out and the Mac's Attic folder left Finder.

## [0.2.1] - 2026-12-14

### Added

- Folder links that are mostly photos and videos open as a gallery of square tiles, and
  every folder link that allows downloads has **Download All**, which sends the folder as
  one zip. It counts as one download toward a link's limit. Shared folders show drawn
  thumbnails instead of loading whole photos.
- **Storage**, from the storage meter in the sidebar, shows what takes up your space by
  kind of file, with the trash and earlier versions, then duplicates (the same file in more
  than one place), videos nobody changed in over a year, and your largest files, each with
  **Move to Trash**. The apps show the same from Account.
- The apps can list every file for Spotlight, so a search on the Mac or iPhone finds files
  in folders never opened there.

## [0.2.0] - 2026-12-14

### Added

- **Request Files…** on a folder makes a link anyone can use to send files into it, without
  an account and without seeing what's already there. Each sender gives their name, files
  with a name already taken get a number, and the folder's owner sees who sent what in
  Activity.
- Private links can allow downloads just once, 5 or 10 times, or not at all (view only).
  The Links page shows how often each link was opened and when, plus the country when
  Attic is reached through Cloudflare.
- Stars: star files and folders from the list, and find them under **Starred** on the web
  and in the apps. **Recent** lists the files changed most recently in everything you can
  see.
- Comments on files, from the file's page and the apps. Typing @ and a username lets that
  person know; the file's owner and earlier commenters hear about new comments too.
- **Activity** shows what others did in your shared folders ("Riley added 12 photos to
  Family"), mentions, comments and files sent to your requests, folded together when they
  come in bursts. The nav shows how many are unread. Old notifications go after 90 days.
- Search finds the words inside files, not just their names: text and code files, PDFs,
  Word, Excel, PowerPoint and OpenDocument files, and writing in photos (read with
  Tesseract, in English). Results show the passage that matched, on the web, in the apps
  and for AI assistants. Files are read in the background, a few at a time, so a big
  library takes a while to be searchable the first time.
- Thumbnails of photos, videos, PDFs and song covers, drawn once per version and kept in
  the system folder. The web file list and grid use them instead of loading whole photos.
- **Deleted** on a folder's page lists what was deleted from it, to restore in place.
- **Rewind…** on a folder's page puts it back as it was at an earlier time: deleted files
  come back from the trash, edited files go back to the version they had, and files added
  since go to the trash. It shows what will change first, and nothing is lost: today's
  versions stay and removed files wait in the trash. Renames and moves aren't undone.
- The image ships `pdftotext`, `unzip` and Tesseract for search (about 40 MB more).
- Install on a Mac mini with Docker Desktop: `install.sh` runs on macOS without `sudo`,
  suggests the first external drive, refuses network shares and non-Mac file systems, and
  names the container after the Mac's Bonjour name. See the Mac mini section in
  [Install](docs/install.md).

### Changed

- A file's details, on its page and on share links, are shorter: no SHA-256, exact byte
  count or media type, in compact rows in a narrower side panel.

### Fixed

- "Never" works for link expiry. The longest a link can last now defaults to no limit
  instead of 365 days, and servers still on the old 365-day default move to no limit. A
  limit an admin set in **Server › Settings** stays.
- The Docker Desktop example uses the same port inside and out. Attic puts
  `ATTIC_HTTPS_PORT` in the addresses it gives the apps, so a different outside port left
  them unable to connect.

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

[Unreleased]: https://github.com/anthonycastelli/attic-server/compare/v0.2.9...HEAD
[0.2.9]: https://github.com/anthonycastelli/attic-server/compare/v0.2.8...v0.2.9
[0.2.8]: https://github.com/anthonycastelli/attic-server/compare/v0.2.7...v0.2.8
[0.2.7]: https://github.com/anthonycastelli/attic-server/compare/v0.2.6...v0.2.7
[0.2.6]: https://github.com/anthonycastelli/attic-server/compare/v0.2.5...v0.2.6
[0.2.5]: https://github.com/anthonycastelli/attic-server/compare/v0.2.4...v0.2.5
[0.2.4]: https://github.com/anthonycastelli/attic-server/compare/v0.2.3...v0.2.4
[0.2.3]: https://github.com/anthonycastelli/attic-server/compare/v0.2.2...v0.2.3
[0.2.2]: https://github.com/anthonycastelli/attic-server/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/anthonycastelli/attic-server/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/anthonycastelli/attic-server/compare/v0.1.7...v0.2.0
[0.1.7]: https://github.com/anthonycastelli/attic-server/compare/v0.1.6...v0.1.7
[0.1.6]: https://github.com/anthonycastelli/attic-server/compare/v0.1.5...v0.1.6
[0.1.5]: https://github.com/anthonycastelli/attic-server/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/anthonycastelli/attic-server/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/anthonycastelli/attic-server/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/anthonycastelli/attic-server/releases/tag/v0.1.2
