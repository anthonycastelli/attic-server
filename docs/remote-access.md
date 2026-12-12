# Remote access

At home the apps talk to Attic directly. Away from home they switch to a public address,
which you set up in step 5 of the setup wizard. Whichever you choose, the admin console,
the setup wizard and `/_dev` answer only on your home network.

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
2. routes the address to Attic, with `/admin`, `/setup` and `/_dev` answering 404,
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
Block these paths at the proxy so they stay home-only:

```
/admin  /setup  /_dev
```

The proxy must pass `Host` and `X-Forwarded-For`, allow request bodies of at least 10 MB
(uploads are sent in 8 MB chunks), and allow requests to `/api/v1/changes/wait` to stay
open for a minute (the apps wait there for live updates).
