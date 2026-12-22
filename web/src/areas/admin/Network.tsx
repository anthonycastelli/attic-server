import { type FormEvent, useState } from "react";
import { Icon } from "../../components/Icon";
import { LoadError, Loading } from "../../components/Status";
import { errorMessage, get, post, put } from "../../lib/api";
import { useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import { AdminNav } from "./parts";
import type { NetworkPage } from "./types";

/// Server › Network: how phones and laptops reach Attic away from home. Secrets go in and
/// never come back; after a change the log shows what it did.
export function Network() {
  useTitle("Network – Server");
  const { data, error, reload, setData } = useLoad(() => get<NetworkPage>("web/admin/network"), []);
  return (
    <>
      <AdminNav />
      <h1>Network</h1>
      <p className="lede">How phones and laptops reach Attic when they're away from home. Share links and invites use this address too. The apps pick up a change on their own, without signing in again.</p>
      {error ? <LoadError message={error} retry={reload} /> : data ? <NetworkForm page={data} setPage={setData} reload={reload} /> : <Loading />}
    </>
  );
}

function NetworkForm({ page, setPage, reload }: { page: NetworkPage; setPage: (page: NetworkPage) => void; reload: () => void }) {
  const [mode, setMode] = useState(page.mode);
  const [apiToken, setAPIToken] = useState("");
  const [publicHostname, setPublicHostname] = useState(page.cloudflareHost);
  const [authKey, setAuthKey] = useState("");
  const [tailnetName, setTailnetName] = useState(page.tailnetName);
  const [remoteProxyURL, setRemoteProxyURL] = useState(page.proxyURL);
  const [saved, setSaved] = useState(false);
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);

  async function run(change: () => Promise<NetworkPage>, savedAfter: boolean) {
    setBusy(true);
    setSaved(false);
    setError(undefined);
    try {
      const next = await change();
      setPage(next);
      setAPIToken("");
      setAuthKey("");
      setSaved(savedAfter);
    } catch (failure) {
      setError(errorMessage(failure));
      // The log shows how far it got.
      reload();
    } finally {
      setBusy(false);
    }
  }

  function save(event: FormEvent) {
    event.preventDefault();
    void run(() => put<NetworkPage>("web/admin/network", { remoteMode: mode, apiToken, publicHostname, authKey, tailnetName, remoteProxyURL }), true);
  }

  const option = (value: NetworkPage["mode"]) => (
    <input type="radio" name="remoteMode" value={value} checked={mode === value} onChange={() => setMode(value)} />
  );

  return (
    <div className="network">
      <div className={`result${page.status.ok ? "" : " failed"}`}>
        <Icon name={page.status.ok ? "check" : "alert"} />
        <div><strong>{page.status.title}</strong><p>{page.status.detail}</p></div>
        {page.canCheck && (
          <button type="button" disabled={busy} onClick={() => void run(() => post<NetworkPage>("web/admin/network/check"), false)}>Check Again</button>
        )}
      </div>
      {saved && <p className="notice" role="status">Saved.</p>}
      {(page.busy || busy) && <p className="notice">A change is still running. {busy ? "This takes a moment." : "Reload this page in a moment to see how it went."}</p>}
      {error && <p className="error" role="alert">{error}</p>}
      {page.events.length > 0 && (
        <pre className="log">{page.events.map((event) => `${event.time}  ${event.area}  ${event.text}${event.ok ? "" : "  (failed)"}\n`).join("")}</pre>
      )}
      {page.helperLog.length > 0 && (
        <details className="helper-log">
          <summary>Latest from {page.helperName}</summary>
          <pre className="log">{page.helperLog.map((line) => line + "\n").join("")}</pre>
        </details>
      )}

      <form className="settings" onSubmit={save}>
        <p className="hint">At home, devices use <strong>{page.homeAddress}</strong>.{!page.isLocal && " You're on the away-from-home address now: if you change it, this page stops answering, and you open Attic again at the new one. Home only closes it until you're back home."}</p>
        <div className="choice">
          <label className="option">{option("home")}<span><strong>Home only</strong><small>Apps sync at home. Share links work only on your network. Turning this on removes the tunnel or leaves the tailnet.</small></span></label>
        </div>
        <div className="choice">
          <label className="option">{option("cloudflare")}<span><strong>Cloudflare Tunnel</strong><small>Attic creates the tunnel and one public address, then tests it from the internet. All of Attic opens there, these Server pages included, after signing in.</small></span></label>
          <div className="choice-fields">
            <div className="pair">
              <label className="field">Cloudflare API token
                <input type="password" value={apiToken} autoComplete="off" onChange={(event) => setAPIToken(event.target.value)}
                  placeholder={page.hasCloudflareToken ? "Saved. Leave blank to keep it." : "Tunnel, DNS and Zone access"} />
              </label>
              <label className="field">Public address
                <input type="text" value={publicHostname} placeholder="attic.yourdomain.com" autoCapitalize="none" spellCheck={false}
                  onChange={(event) => setPublicHostname(event.target.value)} />
              </label>
            </div>
            {page.hasCloudflareToken && <p className="hint">Keep the address to replace only the token. A new address makes a new tunnel and removes the old one.</p>}
          </div>
        </div>
        <div className="choice">
          <label className="option">{option("tailscale")}<span><strong>Tailscale</strong><small>Only devices on your tailnet can reach Attic. Share links stay home-only.</small></span></label>
          <div className="choice-fields">
            <div className="pair">
              <label className="field">Tailscale auth key
                <input type="password" value={authKey} autoComplete="off" onChange={(event) => setAuthKey(event.target.value)}
                  placeholder={page.hasTailscaleKey ? "Saved. Leave blank to keep it." : "tskey-auth-…"} />
              </label>
              <label className="field">Machine's full name
                <input type="text" value={tailnetName} placeholder="attic.tail1234.ts.net" autoCapitalize="none" spellCheck={false}
                  onChange={(event) => setTailnetName(event.target.value)} />
              </label>
            </div>
            {page.hasTailscaleKey && <p className="hint">Paste a new key to sign this server in to the tailnet again.</p>}
          </div>
        </div>
        <div className="choice">
          <label className="option">{option("own-proxy")}<span><strong>Own proxy</strong><small>You already publish Attic another way.</small></span></label>
          <div className="choice-fields">
            <label className="field">Public HTTPS address
              <input type="text" value={remoteProxyURL} placeholder="https://files.example.com" autoCapitalize="none" spellCheck={false}
                onChange={(event) => setRemoteProxyURL(event.target.value)} />
            </label>
          </div>
        </div>
        <div className="setup-actions"><span /><button className="primary" type="submit" disabled={busy}>Save</button></div>
      </form>
    </div>
  );
}
