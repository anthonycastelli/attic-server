import type { FormEvent } from "react";
import { Link } from "react-router";
import { Icon } from "../../components/Icon";
import { fields, number, type StepProps } from "./types";

/// How devices reach Attic, at home and away. Saving stays on the page when there's
/// something to show: a tunnel's log, or the HTTPS address the wizard moves to.
export function Network({ page, save, busy }: StepProps) {
  const n = page.network!;
  const homeMode = n.mode !== "domain" && n.mode !== "own-proxy" ? "attic-local" : n.mode;
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const f = fields(event);
    void save({
      mode: f.mode, localName: f.localName, port: number(f.port), hostname: f.hostname, proxyURL: f.proxyURL,
      remoteMode: f.remoteMode, apiToken: f.apiToken, publicHostname: f.publicHostname,
      authKey: f.authKey, tailnetName: f.tailnetName, remoteProxyURL: f.remoteProxyURL,
    });
  }
  const log = n.events.map((e) => `${e.time}  ${e.area}  ${e.text}${e.ok ? "" : "  (failed)"}\n`).join("");
  return (
    <form className="setup-form" onSubmit={submit}>
      {n.remoteResult && (
        <div className="result"><Icon name="check" /><div><strong>Remote access is on</strong><p>{n.remoteResult}</p></div>
          {n.httpsHandoff
            ? <a className="button primary" href={n.httpsHandoff}>Continue</a>
            : <Link className="button primary" to="/setup/owner-account">Continue</Link>}
        </div>
      )}
      {n.httpsHandoff && !n.remoteResult && (
        <div className="result"><Icon name="check" /><div><strong>HTTPS is on</strong><p>The rest of setup, including your password, continues at <strong>{n.httpsAddress}</strong>. Use that address from now on.</p></div><a className="button primary" href={n.httpsHandoff}>Continue</a></div>
      )}
      {n.events.length > 0 && <pre className="log">{log}</pre>}

      <h2>At home</h2>
      {n.lanAddress && <p className="hint">Attic found your server at <strong>{n.lanAddress}</strong>.</p>}
      <div className="choice">
        <label className="option"><input type="radio" name="mode" value="attic-local" defaultChecked={homeMode === "attic-local"} /><span><strong>Your server's own name</strong> <em>Recommended</em><small>Devices on your network already find it by this name. Browsers open it at {n.homeHTTPAddress}, plain HTTP the way most home devices work, so there's no certificate to trust. The Attic apps always connect encrypted.</small></span></label>
        <div className="choice-fields">
          <div className="pair">
            <label className="field">Name on your network<input type="text" name="localName" defaultValue={n.localName} autoCapitalize="none" spellCheck={false} /></label>
            <label className="field">Encrypted port for the apps<input name="port" type="number" defaultValue={n.port.port} readOnly={n.port.reason === "fixed"} /></label>
          </div>
          {n.port.reason === "taken"
            ? <p className="hint">Your NAS's own web interface already uses 443, so the apps use 8443.</p>
            : n.port.reason === "fixed"
              ? <p className="hint">Set by <code>ATTIC_HTTPS_PORT</code> in the container's settings.</p>
              : <p className="hint">If your NAS's web interface needs 443 later, pick 8443.</p>}
        </div>
      </div>
      <div className="choice">
        <label className="option"><input type="radio" name="mode" value="domain" defaultChecked={homeMode === "domain"} /><span><strong>A name on your domain</strong><small>Points to this server at home, with a Let's Encrypt certificate, so browsers use HTTPS at home too.</small></span></label>
        <div className="choice-fields">
          <label className="field">Name<input type="text" name="hostname" defaultValue={n.homeHost} placeholder="attic.yourdomain.com" autoCapitalize="none" /></label>
        </div>
      </div>
      <div className="choice">
        <label className="option"><input type="radio" name="mode" value="own-proxy" defaultChecked={homeMode === "own-proxy"} /><span><strong>My reverse proxy handles HTTPS</strong><small>Pass Host, X-Forwarded-For and X-Forwarded-Proto to Attic's port {n.port.port}.</small></span></label>
        <div className="choice-fields">
          <label className="field">Proxy address<input type="text" name="proxyURL" defaultValue={n.homeProxyURL} placeholder="https://files.example.com" autoCapitalize="none" /></label>
        </div>
      </div>

      <h2>Away from home</h2>
      <p className="hint">How phones and laptops reach Attic when they're out, always over HTTPS. Share links use this address when it's on.</p>
      <div className="choice">
        <label className="option"><input type="radio" name="remoteMode" value="home" defaultChecked={n.remoteMode === "home"} /><span><strong>Home only</strong><small>Apps sync at home. Share links work only on your network.</small></span></label>
      </div>
      <div className="choice">
        <label className="option"><input type="radio" name="remoteMode" value="cloudflare" defaultChecked={n.remoteMode === "cloudflare"} /><span><strong>Cloudflare Tunnel</strong><small>Attic creates the tunnel and one public address, then tests it from the internet. All of Attic opens there after signing in; only this setup stays home-only.</small></span></label>
        <div className="choice-fields">
          <div className="pair">
            <label className="field">Cloudflare API token<input name="apiToken" type="password" autoComplete="off" placeholder={n.remoteMode === "cloudflare" ? "Saved. Paste one only to replace it" : "Tunnel, DNS and Zone access"} /></label>
            <label className="field">Public address<input type="text" name="publicHostname" defaultValue={n.remoteMode === "cloudflare" ? n.remoteHost : undefined} placeholder="attic.yourdomain.com" autoCapitalize="none" /></label>
          </div>
        </div>
      </div>
      <div className="choice">
        <label className="option"><input type="radio" name="remoteMode" value="tailscale" defaultChecked={n.remoteMode === "tailscale"} /><span><strong>Tailscale</strong><small>Only devices on your tailnet can reach Attic. Share links stay home-only.</small></span></label>
        <div className="choice-fields">
          <div className="pair">
            <label className="field">Tailscale auth key<input name="authKey" type="password" autoComplete="off" placeholder={n.remoteMode === "tailscale" ? "Saved. Paste one only to replace it" : "tskey-auth-…"} /></label>
            <label className="field">Machine's full name<input type="text" name="tailnetName" defaultValue={n.remoteMode === "tailscale" ? n.remoteHost : undefined} placeholder="attic.tail1234.ts.net" autoCapitalize="none" /></label>
          </div>
        </div>
      </div>
      <div className="choice">
        <label className="option"><input type="radio" name="remoteMode" value="own-proxy" defaultChecked={n.remoteMode === "own-proxy"} /><span><strong>Own proxy</strong><small>You already publish Attic another way.</small></span></label>
        <div className="choice-fields">
          <label className="field">Public HTTPS address<input type="text" name="remoteProxyURL" defaultValue={n.remoteProxyURL} placeholder="https://files.example.com" autoCapitalize="none" /></label>
        </div>
      </div>
      <div className="setup-actions">
        <Link className="button" to="/setup/storage">Back</Link>
        <button className={n.remoteResult ? "button" : "primary"} type="submit" disabled={busy}>{n.remoteResult ? "Save changes" : "Save and continue"}</button>
      </div>
    </form>
  );
}
