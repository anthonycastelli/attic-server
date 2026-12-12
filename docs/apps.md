# Apps

## Signing in

At home, the welcome screen lists the Attic servers on your network: each server announces
itself over Bonjour once the setup wizard's network step is done, whatever the server is
called. Pick yours and sign in. The first time the app asks, allow it to find devices on
your local network; without that it can't see the server. If your server isn't listed
(you're away, or the network blocks Bonjour), tap **Enter Server Address** and type the
address from the setup wizard, like `intersect.local:8443`. The first time an app connects
at home it remembers the server's certificate, and it refuses a different one later.

Family members you invited open the invite link on their phone or Mac, which fills in the
server and the invite code; they only choose a password.

Once someone has connected Apple or Google in **Account › Sign-in methods**, the sign-in
screen's **Sign in with Apple** and **Sign in with Google** buttons sign them straight in.
See [Google and Apple sign-in](sign-in.md).

## Mac

Attic appears in the Finder sidebar under Locations. Files download when opened and can be
kept offline from the context menu. Right-click any item for Attic's actions:

- **Copy Link** and **Private Link…** (password, expiry, download and upload settings)
- **Share With…** for shared folders
- **File Info** and **Version History**

Choose which actions show in **Settings › Finder**. Admins also get **Settings › Admin** for
people, storage and links.

### Forgotten passwords

There's no email reset. An admin sets a new password instead: **Set Password** beside the
person in the web console's People page, Control-click them in **Settings › Admin** on a
Mac, or swipe left on them in **Account › Admin** on iPhone. By default this signs out
their devices. Admins can set members' passwords; only the owner can set an admin's.
**Sign-In Code** is the other way: it gives the person a one-time code to choose their own.

## iPhone and iPad

The app has four tabs: **Files**, **Shared** (shared folders and your links), **Activity**
and **Account**. Turn on **Show in Files** to browse and save to Attic from any app.
Uploads, new folders, renames and deletes work in the app and in Files.
