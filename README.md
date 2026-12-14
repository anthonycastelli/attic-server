<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/attic-lockup-on-dark.svg">
    <img src="docs/images/attic-lockup.svg" alt="Attic" width="280">
  </picture>
</p>

<p align="center">
  <strong>Your family's files, on a server you own.</strong><br>
  A self-hosted Dropbox replacement that lives in Finder, the Files app and your browser.
</p>

<p align="center">
  <a href="docs/getting-started.md"><strong>Get started</strong></a> ·
  <a href="docs/install.md">Install</a> ·
  <a href="docs/upgrade.md">Upgrade</a> ·
  <a href="docs/README.md">Docs</a> ·
  <a href="https://github.com/anthonycastelli/attic-app">Mac and iPhone app</a>
</p>

<p align="center">
  <a href="https://github.com/sponsors/anthonycastelli"><img src="https://img.shields.io/badge/Sponsor-%E2%9D%A4-ea4aaa?style=for-the-badge&logo=githubsponsors&logoColor=white" alt="Sponsor Attic on GitHub"></a>
  <a href="LICENSE.md"><img src="https://img.shields.io/badge/License-FSL--1.1--ALv2-2b3a8c?style=for-the-badge" alt="License: FSL-1.1-ALv2"></a>
  <img src="https://img.shields.io/badge/Docker-amd64%20%7C%20arm64-2496ed?style=for-the-badge&logo=docker&logoColor=white" alt="Docker image for amd64 and arm64">
</p>

<p align="center">
  <img src="docs/screenshots/web-browse.png" alt="The Attic web file browser in grid view" width="100%">
</p>

## What is Attic?

Attic is one Docker container that turns a NAS or any Linux box into your family's own
cloud drive. Everyone gets a private folder, you share the ones you choose, and the apps
put it all in the Finder sidebar on a Mac and in the Files app on iPhone and iPad.

Your files stay normal files in a normal folder (`users/<name>/…`), not blobs in a
database. You can still open them over SMB or in your NAS's own file manager, and Attic
notices changes made there. If you ever stop using Attic, your files are just there.

## Features

**Everywhere you already work**
- **Finder on the Mac.** Attic shows up under Locations. Files download when you open
  them, and you can keep any folder offline.
- **Files on iPhone and iPad.** Browse, save, upload and rename from any app.
- **A web app.** Previews photos, video, audio, PDFs, text and Markdown, with Picture in
  Picture for video. Light and dark.
- **Search inside files.** Finds the words in text and code, PDFs, Word, Excel,
  PowerPoint and OpenDocument files, and writing in photos, and shows the passage that
  matched.
- **Apps that fit in.** Spotlight finds Attic files on the Mac and iPhone, Shortcuts and
  Siri can upload or get a link, widgets show storage and recent files, and Camera
  Uploads backs up your iPhone's photos and videos.
- **Starred and Recent**, to get back to what you use most and what changed lately.

**Sharing and working together**
- **Links** for any file or folder, with an optional password, expiry date, and download
  or upload permissions. Right-click › Copy Link in Finder.
- **Download limits.** A private link can allow one download, five, ten, or viewing only.
- **Photo galleries.** Folder links full of photos open as a gallery, with Download All
  as one zip.
- **Request Files.** A link anyone can use to send files into a folder, without an account
  and without seeing what's already there.
- **Shared folders** between people on the same server.
- **Comments and mentions** on any file. Type @ and a name to let someone know.
- **Activity** shows who added what to your shared folders, with notifications in the apps.

**Safe by default**
- **Version history and trash** on every file, kept as long as you choose.
- **Rewind** a folder to how it was at an earlier time, after seeing what will change,
  or restore what was deleted from it in place.
- **Two-factor sign-in**, plus Sign in with Apple and Google if you want it.
- **HTTPS at home** with its own certificate, and the apps pin it on first connect.
- **Nightly index backups**, and `attic doctor` to check everything is healthy.

**Run by you**
- **A setup wizard** that walks you through storage, network, your account and invites.
- **Server pages** for people, settings, quotas, links and storage.
- **Storage cleanup** for everyone: what takes up their space, duplicates, old videos and
  their largest files.
- **Remote access** through Cloudflare Tunnel, Tailscale or your own reverse proxy.
- **AI assistants.** An MCP endpoint (with OAuth) lets Claude and other clients work with
  your files, if you turn it on.
- **One-command install and upgrade**, with automatic rollback if an upgrade fails.

## Screenshots

<p align="center">
  <img src="docs/screenshots/web-video-dark.png" alt="A video playing in the viewer, in dark mode" width="49%">
  <img src="docs/screenshots/web-markdown.png" alt="A Markdown file shown rendered, with its details" width="49%">
</p>
<p align="center">
  <img src="docs/screenshots/web-admin-people.png" alt="The Server People list with quota bars" width="49%">
  <img src="docs/screenshots/web-share-dark.png" alt="A shared link's public page, in dark mode" width="49%">
</p>
<p align="center">
  <img src="docs/screenshots/iphone-files.png" alt="The Files tab in the iPhone app" width="24%">
  <img src="docs/screenshots/iphone-folder-dark.png" alt="A folder in the iPhone app, in dark mode" width="24%">
  <img src="docs/screenshots/iphone-photo-dark.png" alt="A photo opened in the iPhone app" width="24%">
  <img src="docs/screenshots/iphone-shared.png" alt="Shared folders and links in the iPhone app" width="24%">
</p>
<p align="center">
  <img src="docs/screenshots/mac-setup.png" alt="Adding Attic to Finder in the Mac app, with its menu bar window" width="49%">
  <img src="docs/screenshots/mac-settings-dark.png" alt="Finder and Sync settings in the Mac app, in dark mode" width="49%">
</p>

## Get started

You need a NAS or Linux machine with Docker (Synology, Unraid, TrueNAS, a Raspberry Pi 4
or newer, or any server), and about 15 minutes. On the NAS, run:

```bash
curl -fsSL https://raw.githubusercontent.com/anthonycastelli/attic-server/main/deploy/install.sh -o attic-install.sh && sudo sh attic-install.sh
```

The installer asks a few questions, starts Attic, and prints the address to open and a
one-time setup token. The setup wizard takes it from there.

- **[Getting started](docs/getting-started.md)**: from nothing to your family signed in, step by step.
- **[Install guide](docs/install.md)**: every option, Docker Compose, Synology, Unraid and plain Linux.
- **[Upgrade guide](docs/upgrade.md)**: moving to a new version, with a backup and automatic rollback.

## Documentation

| Guide | For |
| --- | --- |
| [Getting started](docs/getting-started.md) | The short path: install, setup wizard, apps, invites |
| [Install](docs/install.md) | Running the container on a NAS or Linux box, and the setup wizard |
| [Upgrade](docs/upgrade.md) | Updating to a new release, and rolling back |
| [Remote access](docs/remote-access.md) | Reaching Attic away from home |
| [Apps](docs/apps.md) | The Mac and iPhone apps, Finder actions and sharing |
| [Passkeys, Google and Apple sign-in](docs/sign-in.md) | Letting people sign in with a passkey, Google or Apple |
| [AI assistants](docs/assistants.md) | Connecting Claude and other MCP clients to your files |
| [Moving to another NAS](docs/moving.md) | Taking Attic, its people, devices and links to a new NAS |
| [Backups and the CLI](docs/backups.md) | Index backups, `attic doctor`, `backup`, `restore` and `setup reset` |
| [Development](docs/development.md) | Building from source, dev mode, tests and the code layout |

## Support Attic

Attic is built and maintained by one person in their spare time. If it keeps your
family's photos safe, or saves you a cloud storage bill, please consider sponsoring it.

<a href="https://github.com/sponsors/anthonycastelli"><img src="https://img.shields.io/badge/Sponsor%20Attic-%E2%9D%A4-ea4aaa?style=for-the-badge&logo=githubsponsors&logoColor=white" alt="Sponsor Attic on GitHub"></a>

Bug reports, ideas and pull requests are welcome too.

## Repositories

Attic is three repositories:

| Repo | What's there |
| --- | --- |
| [attic-server](https://github.com/anthonycastelli/attic-server) | This one: the server, web app, Docker image, install scripts and docs |
| [attic-app](https://github.com/anthonycastelli/attic-app) | The Mac and iPhone/iPad app, with the Finder and Files extensions |
| [attic-api](https://github.com/anthonycastelli/attic-api) | The API models shared by the server and the apps |

To build from source, see [Development](docs/development.md).

## License

Attic is source-available under the [Functional Source License 1.1, Apache 2.0 future license](LICENSE.md) (FSL-1.1-ALv2).
You can use, self-host, modify and share it, for yourself, your family or your company.
You can't sell it, or a hosted service built on it, as a product that competes with Attic.
Two years after each release, that release also becomes available under the Apache License 2.0.
