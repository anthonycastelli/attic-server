# Remote access

At home the apps talk to Attic directly. Away from home they switch to a public address,
which you set up in the setup wizard or later in **Server › Network**. Everything works at
the public address once you've signed in, the Server pages included (admins only). Only the
first-run setup wizard answers just on your home network.

Admins can manage the whole server from the public address, so give each admin account a strong
password and two-factor, or a passkey.

## Cloudflare Tunnel (recommended)

You need a domain on Cloudflare. Create an API token at
**My Profile › API Tokens › Create Token** with these permissions:

| Permission | Level |
| --- | --- |
| Account › Cloudflare Tunnel | Edit |
| Zone › DNS | Edit |
| Zone › Zone | Read |

Paste the token and the address you want (for example `files.example.com`) into the
wizard. Attic then:

1. creates a tunnel named after your server,
2. routes the address to Attic, with only `/setup` and `/_dev` answering 404,
3. adds a CNAME record pointing at the tunnel,
4. starts `cloudflared` inside the container and tests the address from the internet.

If any step fails, Attic removes what it created, so you can fix the token and try again.

## Tailscale

Attic can run Tailscale itself: paste an auth key in the wizard and the family's devices on
your tailnet reach Attic at its Tailscale name. If you'd rather run Tailscale as its own
container, use the `tailscale` profile in `deploy/compose.yml`:

```bash
TS_AUTHKEY=tskey-... docker compose --profile tailscale up -d
```

## Your own reverse proxy

Point your proxy at `http://<server>:8080` and enter its public address in the wizard.
Block `/setup` at the proxy, so first-run setup stays home-only.

The proxy must pass `Host` and `X-Forwarded-For`, allow request bodies of at least 10 MB
(uploads are sent in 8 MB chunks), and allow requests to `/api/v1/changes/wait` to stay
open for a minute (the apps wait there for live updates).

## Short links

Share links can use short domains, like a bit.ly link: `https://atc.li/abc123` instead of
`https://attic.yourdomain.com/files/Xb7k2Qp9LmRt4VwZ8sYc1a`. Each link gets its own six-character
code. Once a domain is set, Copy Link in the web pages and the apps gives the short form.

Add domains in **Server › Links › Short links**, after remote access is working. You can add
several. The first is the default, and **Make Default** moves another one to the top.
Everyone's links use the default unless they pick another domain, or turn short links off, on
their **Account** page. Changing the domain changes how existing links are shown, but every
code works on every short domain, so links already sent keep working. So do short links from
before codes, which carried the whole link token.

- **With a Cloudflare Tunnel**, Attic adds the DNS record and the tunnel route itself. Add the
  short domain to the same Cloudflare account first, and give the API token from setup
  **Zone · DNS · Edit** on it as well.
- **With Tailscale or your own proxy**, point the domain at Attic the same way as its main address.

A short domain answers only `/<code>`, with a redirect to the link's page on the main address.
Everything else on it, sign-in and the Server pages included, is a 404. More than 30 codes that
match no link from one address in 15 minutes get a 429 until the window passes.

If you set up the Cloudflare Tunnel again from scratch, remove and add the short domains again
afterwards so their records point at the new tunnel.
