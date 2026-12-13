# Getting started

From nothing to your family's files in Finder, in about 15 minutes.

## What you need

- **A NAS or Linux machine with Docker.** Synology (DSM 7.2 or newer with Container
  Manager), Unraid, TrueNAS, a Raspberry Pi 4 or newer, or any 64-bit Linux server. The
  image runs on both Intel/AMD (`amd64`) and ARM (`arm64`).
- **SSH access to it**, to run the installer. On Synology, turn on SSH in
  **Control Panel › Terminal & SNMP**.
- **A Mac or iPhone on macOS 26 or iOS 26** for the apps. Any browser works for the web app.

## 1. Install the server

Sign in to the NAS over SSH and run:

```bash
curl -fsSL https://raw.githubusercontent.com/anthonycastelli/attic-server/main/deploy/install.sh -o attic-install.sh && sudo sh attic-install.sh
```

It asks three things, each with a default you can keep by pressing Return:

- **Files folder**: where everyone's files will live, like `/volume1/Attic`.
- **User and group IDs** Attic runs as: the NAS user whose files these are, so they stay
  editable over SMB.
- **Time zone.**

Then it starts Attic and prints a box with the address to open and a **one-time setup
token**. Keep that window open.

Prefer to do it by hand, or use Docker Compose or Synology's Container Manager? See the
[Install guide](install.md).

## 2. Run the setup wizard

Open the address from the box, like `http://nas.local:8080/setup`, on a computer on your
home network, and paste the setup token. The wizard walks you through:

1. **System check**: makes sure the folder, free space and file watching are fine.
2. **Storage**: how much space each person gets, and how long versions and trash are kept.
3. **Home network**: the server's address and HTTPS port. After this step the wizard moves
   to HTTPS and offers Attic's certificate to trust.
4. **Your account**: the owner's username, password and an authenticator code.
5. **Remote access**: home only, Cloudflare Tunnel, Tailscale or your own proxy. You can
   change this later; see [Remote access](remote-access.md).
6. **Email, features and invites**: turn web browsing, public links and AI assistants on
   or off, and make invite links for your family.

At the end, download `settings.json` and keep it somewhere safe, with your other backups.

## 3. Install the apps

Get the Mac and iPhone/iPad app from [attic-app](https://github.com/anthonycastelli/attic-app).
At home, its welcome screen lists your server; pick it and sign in. Away from home, choose
**Enter Server Address** and type the address from the wizard.

- **On a Mac**, Attic appears in the Finder sidebar under Locations. Files download when
  you open them; right-click for **Copy Link**, **Share With…** and **Version History**.
- **On iPhone and iPad**, turn on **Show in Files** to use Attic from any app.

More in [Apps](apps.md).

## 4. Invite your family

Send each person the invite link from the wizard, or make new ones with **Invite Person** in the web app's **Server › People**.
They open it on their phone or Mac, choose a password, and they're in, with their own
private folder. Share a folder with them from Finder or the web app with **Share With…**.

## 5. Keep it running

- **Upgrades**: one command, with a backup and automatic rollback. See [Upgrade](upgrade.md).
- **Backups**: Attic backs up its index every night. Back up the files folder itself the
  way you back up the rest of your NAS. See [Backups and the CLI](backups.md).
- **Health check**: `docker exec -it attic attic doctor` checks everything and says what
  to fix.

## Something not working?

- **The installer says a container already exists.** Attic is already installed; use the
  [Upgrade guide](upgrade.md) instead.
- **The setup token expired.** It lasts 24 hours. Restart the container
  (`docker restart attic`) and read the new one with `docker logs attic`.
- **The apps don't list the server.** Bonjour needs host networking and both devices on
  the same network. Type the server's address instead.

Still stuck? [Open an issue](https://github.com/anthonycastelli/attic-server/issues).
