# Passkeys, Google and Apple sign-in

People can sign in with a passkey, Google or Apple as well as their password. A Google or Apple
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

## Passkeys

A passkey signs in with Face ID, Touch ID or the device's PIN, and it stands in for the
two-factor code: someone with two-factor on who signs in with a passkey isn't asked for
it. Passkeys need no setup on the server.

- **Adding one:** sign in on the web, open **Account › Passkeys** and choose **Add a
  Passkey**. iCloud Keychain, Google Password Manager, 1Password and security keys all work.
- **Signing in:** on the sign-in page, choose **Sign In With a Passkey**, or pick the
  passkey from the username field's suggestions. The two-factor code page also offers
  **Use a Passkey Instead**. The Mac and iPhone apps have **Sign In with a Passkey**,
  which opens the server's page in a browser sheet.
- **Addresses:** a passkey belongs to the address it was added on. Browsers only use
  passkeys on an https address with a name, such as the one from
  [Remote access](remote-access.md), or `localhost`. Add it at the address you sign in at;
  the apps use the public address, so add yours there.
- **Removing one:** **Remove** beside it in Account. Admins see how many passkeys each
  person has in **Server › People**.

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
- **Account:** lists the password, any connected accounts and any passkeys, with
  **Remove**, **Connect** and **Add a Passkey** buttons. One Google or Apple account can belong to only one person.
- **Invites:** new family members still choose a password from their invite link, then can
  connect Google or Apple.

Every connect, remove, passkey added or removed, and sign-in is written to the audit log.
