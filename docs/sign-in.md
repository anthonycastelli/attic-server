# Google and Apple sign-in

People can sign in with Google or Apple as well as their password. A Google or Apple
account never creates an Attic account by itself: each person first signs in with their
password and connects Google or Apple from **Account** (on the web, or in the Mac and
iPhone apps). After that, the button signs them straight in. Two-factor still applies.

| Where | What it needs |
| --- | --- |
| Sign in with Apple in the Mac and iPhone apps | Nothing. It's on by default; turn it off in **Server › Sign-in** |
| Sign in with Apple on the web | A public https address and an Apple Services ID |
| Google, on the web and in the apps | A public https address and a Google OAuth client |

The public address is the one from [Remote access](remote-access.md) (a Cloudflare Tunnel
or your own domain). Google and Apple send people back to it after they sign in, so a
home-only address such as `attic.local` won't do. **Server › Sign-in** shows the exact
addresses to paste below.

## Google

1. In the [Google Cloud console](https://console.cloud.google.com/), create a project (or
   pick one) and open **APIs & Services › OAuth consent screen**. Choose **External**, fill
   in the app name ("Attic") and your email, and add the `openid` and `email` scopes.
   While the app is in **Testing**, add each family member's Google address under
   **Test users**, or publish the app.
2. Open **Credentials › Create credentials › OAuth client ID**, type **Web application**.
3. Under **Authorized redirect URIs** add
   `https://<your public address>/auth/google/callback`.
4. Copy the client ID and secret into **Server › Sign-in › Google** and save. The secret is
   stored encrypted with the server's key.

The apps use the same client: they open the sign-in in a browser sheet that comes back to
the app when it's done.

## Sign in with Apple on the web

The apps need no setup. For the web pages you need an Apple Developer account:

1. In [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list/serviceId),
   add a **Services ID** (for example `com.example.attic.web`) and turn on
   **Sign in with Apple**.
2. Configure it with your public address's domain and the return URL
   `https://<your public address>/auth/apple/callback`.
3. Enter the Services ID in **Server › Sign-in** and save.

## Self-built apps

If you build the Mac and iPhone apps under your own bundle ID, tell the server which IDs
its Apple sign-ins come from:

```
ATTIC_APPLE_APP_IDS=com.example.Attic
```

Separate several IDs with commas. The default is the official apps' ID. Your App ID needs
the Sign in with Apple capability; Xcode adds it when it signs the app.

## What people see

- **Sign-in page:** the Google and Apple buttons appear once they're set up. Someone who
  hasn't connected that account yet is told to sign in with their password and connect it
  from Account first.
- **Account:** lists the password and any connected accounts, with **Remove** and
  **Connect** buttons. One Google or Apple account can belong to only one person.
- **Invites:** new family members still choose a password from their invite link, then can
  connect Google or Apple.

Every connect, remove and sign-in is written to the audit log.
