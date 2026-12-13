# Moving to another NAS

Attic can move to a new NAS with everything that makes it the same server: people and
passwords, two-factor, signed-in devices, share links and short links, version history,
trash, the home and away-from-home addresses, Cloudflare Tunnel and Tailscale. The Mac and
iPhone apps keep working without signing in again.

## What moves, and how

| What | Where it lives | How it gets to the new NAS |
| --- | --- | --- |
| Everyone's files | `users/` and `shared/` in Attic's folder | You copy them (below) |
| Older versions and the trash | `.attic/versions`, `.attic/trash` | You copy them with the files |
| The index: accounts, devices, links, history | `.attic/system/attic.sqlite` | The move file |
| The server's keys, which open two-factor secrets and sign-ins | `.attic/system/identity.json` | The move file |
| Attic's HTTPS authority (the apps pin it) and Tailscale's machine key | `.attic/system/helpers` | The move file |
| Settings, addresses and short-link domains | In the index | The move file |

The **move file** (`.atticmove`) is made in **Admin › Move** on the old NAS. It's sealed with
a passphrase you choose (scrypt and AES-GCM), so the keys never leave the NAS in the clear.
The index in it is a consistent snapshot, taken the moment Attic turns read-only.

Files are copied by your NAS's own tools, which are faster and resumable: Hyper Backup,
Shared Folder Sync, a USB disk, or `rsync`. Many of them drop the extended attribute Attic
keeps each file's ID in. That's fine: the restore checks every file and writes the IDs back
before Attic looks at the folder, so nothing is taken for a new file.

## Steps

1. **Install Attic on the new NAS** with `deploy/install.sh` (see [Install](install.md)).
   Stop at the setup page: don't create an owner there.

2. **Copy the files** from the old NAS's Attic folder to the new one's, the hidden `.attic`
   folder included but not `.attic/system`. Attic keeps running on the old NAS, so this
   first copy can take as long as it needs. With rsync from the new NAS:

   ```bash
   sudo rsync -aHX --info=progress2 --exclude=/.attic/system intersect:/volume1/Attic/ /volume1/Attic/
   ```

   The files should belong to the user Attic runs as on the new NAS (`--uid`/`--gid` of the
   install script, 1026:100 on Synology), for example `sudo chown -R 1026:100 /volume1/Attic`.

3. **Make the move file** on the old NAS: **Admin › Move**, choose a passphrase, **Make Move
   File**. From then on the old Attic is read-only: people can open and download files, but
   uploads, renames, new links and sign-ins from the apps wait. The apps retry on their own.
   The file is written to `.attic/move/` in Attic's folder, and the page offers it to
   download too. Ask people not to change files over SMB until the move is done.

4. **Copy again**, the same way. It's quick: only what changed, plus the move file.

5. **Stop Attic on the old NAS**, so the two don't both answer for the same server (Tailscale
   would see the same machine twice, and a Cloudflare tunnel would split traffic):

   ```bash
   sudo docker stop attic
   ```

6. **Restore on the new NAS.** Open its setup page, enter the setup token from
   `sudo docker logs attic` and choose **Unlock and restore from another NAS**. Pick the move
   file, enter the passphrase, check the NAS's name and choose **Check and Restore**.

   Attic opens the file, checks that it's complete and from a version it understands,
   checks that every file the index lists is in the folder, then restarts as the old
   server. On that start it writes back any file IDs the copy dropped, before anything else
   looks at the folder. **Admin › Move** shows the result of that check.

7. **Check, then retire the old NAS.** Sign in, open a few files and share links, and look at
   **Admin › Move › Last file check**. Keep the old NAS's folder until you're happy.

To back out before step 6, choose **Cancel the Move** on the old NAS: it deletes the move
file and takes changes again. Don't restore a cancelled move file afterwards; make a new one.

## What the restore refuses

- A wrong passphrase, or a file that's cut short, edited or damaged anywhere (every part is
  checked, and the parts are bound to each other and to the header).
- A file from a newer Attic than the one on the new NAS: upgrade the new NAS first.
- A folder with none of the people's folders in it: the files haven't been copied yet.
- Files Attic can't write its ID to: fix the owner with `chown` (above).
- Some indexed files missing: the page lists them. Copy them and try again, or tick
  **Restore anyway**; Attic then forgets those files, with their links and history.

Nothing is deleted: the new NAS's own fresh index and keys are kept in
`.attic/system/move/replaced-<time>`.

## Devices and addresses

The apps know the server by its ID, which moves with it, and by its addresses.

- **At home**, with Attic's own `.local` name (`http://intersect.local:8080`): the simplest
  is to give the new NAS the old one's name (rename the old one first). The restore page
  asks for the name to use; with the old name, nothing changes for anyone.
- **With a new name**, apps that also have an away-from-home address (Cloudflare Tunnel, or
  your own proxy) reach Attic there and pick up the new home address on their own. Apps
  with only the home address need to sign in again.
- **With your own domain at home**, point its DNS record at the new NAS's IP.
- **Cloudflare Tunnel** moves as it is: the new NAS runs the same connector.
- **Tailscale**: the new NAS takes over the machine and its name on the tailnet.

## Without the move file

If you stop Attic on the old NAS first, you can also copy the whole folder,
`.attic/system` included, and install on the new NAS over it: the install script uses the
existing `.attic` as it is. When Attic starts and sees its folder isn't the one it last
used, it checks every file and writes back missing IDs before the watcher runs. Only do this
with the old Attic stopped, or the copied index may be half-written.

## From the command line

With Attic stopped on the new NAS, the restore also runs from the CLI; it goes in when Attic
starts:

```bash
sudo docker stop attic
sudo docker run --rm -it -v /volume1/Attic:/data ghcr.io/anthonycastelli/attic move restore --file /data/.attic/move/attic-….atticmove
sudo docker start attic
```

`attic move check` checks every file's ID without changing anything, and exits 1 if any
are missing.
