// The wizard's simpler steps. Markup and class names follow the server-rendered pages they
// replace, so setup.css draws them the same.
import { type FormEvent, useState } from "react";
import { Link } from "react-router";
import { Icon } from "../../components/Icon";
import { CopyButton } from "./CopyButton";
import { fields, number, type StepProps } from "./types";

export function Unlock({ page, save, busy }: StepProps) {
  const unlock = page.unlock!;
  // Until a zone is saved, suggest the browser's own.
  const [zone, setZone] = useState(() => {
    const browser = Intl.DateTimeFormat().resolvedOptions().timeZone;
    return unlock.suggestsZone && browser && unlock.timeZones.includes(browser) ? browser : unlock.selectedZone;
  });
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const f = fields(event);
    void save({ token: f.token, name: f.name, timeZone: f.timeZone, restore: f.restore === "1" });
  }
  return (
    <form className="setup-form" onSubmit={submit}>
      <pre className="log">attic  | Attic {page.version} is running in setup mode{"\n"}attic  | Setup token: ATTC-XXXX-XXXX-XXXX</pre>
      <label className="field">Setup token<input type="text" name="token" placeholder="ATTC-7K4Q-92XF-M3LD" autoComplete="off" autoFocus required /></label>
      <p className="hint">Find it in the container log: <code>docker logs attic</code></p>
      <label className="field">Server name<input type="text" name="name" defaultValue={unlock.name} maxLength={60} /></label>
      <p className="hint">Shown in the apps and on share pages.</p>
      <label className="field">Time zone
        <select name="timeZone" value={zone} onChange={(e) => setZone(e.target.value)}>
          {unlock.timeZones.map((z) => <option key={z}>{z}</option>)}
        </select>
      </label>
      <p className="hint">Setup only works from your home network.</p>
      {/* Return submits with the first button, so "continue" comes first; CSS puts restore on the left. */}
      <div className="setup-actions">
        <button className="primary" type="submit" disabled={busy}>Unlock and continue</button>
        <button className="start" type="submit" name="restore" value="1" disabled={busy}>Unlock and restore from another NAS</button>
      </div>
      <p className="hint">Moving Attic from another NAS? Install here, copy the files over, then unlock and restore: people, devices and links come along.</p>
    </form>
  );
}

export function SystemCheck({ page, save, busy, reload }: StepProps) {
  const report = page.systemCheck!;
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    void save({});
  }
  const icon = (status: string) => (status === "pass" ? "check" : status === "attention" ? "alert" : "close");
  return (
    <form className="setup-form" onSubmit={submit}>
      <div className="platform"><strong>{report.platform}</strong><span>{report.platformDetail}</span><span className="pill">{report.passed} passed · {report.attention} attention</span></div>
      <ul className="checks">
        {report.checks.map((c) => (
          <li key={c.id} className={`check ${c.status}`}>
            <span className="icon"><Icon name={icon(c.status)} /></span>
            <div><strong>{c.title}</strong> <small>{c.meta}</small><p>{c.detail}</p>
              {c.fix && (
                <>
                  <div className="fix"><code>{c.fix}</code><CopyButton className="small" text={c.fix}><Icon name="copy" />Copy</CopyButton></div>
                  <p className="hint">{c.fixHelp}</p>
                </>
              )}
            </div>
          </li>
        ))}
      </ul>
      <div className="setup-actions">
        <Link className="button" to="/setup/unlock">Back</Link>
        <span>
          <button className="button" type="button" onClick={reload}>Check again</button>{" "}
          <button className="primary" type="submit" disabled={!report.canContinue || busy}>Continue</button>
        </span>
      </div>
    </form>
  );
}

export function Storage({ page, save, busy }: StepProps) {
  const storage = page.storage!;
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const f = fields(event);
    void save({ quotaGB: f.quotaGB, versions: number(f.versions), trashDays: number(f.trashDays) });
  }
  return (
    <form className="setup-form" onSubmit={submit}>
      <dl className="folders">
        {storage.folders.map((f) => <div key={f.name}><dt>{f.name}</dt><dd><code>{f.path}</code><small>{f.holds}</small></dd></div>)}
      </dl>
      <p className="hint">To use other folders, change <code>ATTIC_DATA</code> and <code>ATTIC_SYSTEM</code> in the compose file and restart Attic. Move what's already there first.</p>
      <label className="field">Default quota per person (GB)<input type="text" name="quotaGB" inputMode="decimal" defaultValue={storage.quotaGB} placeholder="No limit" /></label>
      <p className="hint">Leave empty for no limit. You can set each person's quota later.</p>
      <label className="field">Versions kept per file<input name="versions" type="number" min={0} max={100} defaultValue={storage.versions} /></label>
      <label className="field">Days in the trash<input name="trashDays" type="number" min={1} max={365} defaultValue={storage.trashDays} /></label>
      <div className="setup-actions"><Link className="button" to="/setup/system-check">Back</Link><button className="primary" type="submit" disabled={busy}>Continue</button></div>
    </form>
  );
}

export function Email({ save, busy }: StepProps) {
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const f = fields(event);
    void save({
      skip: f.skip === "1", smtpHost: f.smtpHost, smtpPort: number(f.smtpPort), smtpUser: f.smtpUser,
      smtpPassword: f.smtpPassword, smtpFrom: f.smtpFrom,
    });
  }
  return (
    <form className="setup-form" onSubmit={submit}>
      <label className="field">Mail server<input type="text" name="smtpHost" placeholder="smtp.fastmail.com" /></label>
      <label className="field inline">Port<input name="smtpPort" type="number" defaultValue={587} /></label>
      <label className="field">Username<input type="text" name="smtpUser" autoComplete="off" /></label>
      <label className="field">Password<input name="smtpPassword" type="password" autoComplete="off" /></label>
      <label className="field">From address<input name="smtpFrom" type="email" placeholder="attic@yourdomain.com" /></label>
      <div className="setup-actions">
        <Link className="button" to="/setup/owner-account">Back</Link>
        <span>
          <button className="button" name="skip" value="1" formNoValidate disabled={busy}>Skip</button>{" "}
          <button className="primary" type="submit" disabled={busy}>Continue</button>
        </span>
      </div>
    </form>
  );
}

export function Features({ page, save, busy }: StepProps) {
  const features = page.features!;
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const f = fields(event);
    void save({ links: f.links === "on", linkDays: number(f.linkDays), mcp: f.mcp === "on" });
  }
  return (
    <form className="setup-form" onSubmit={submit}>
      <label className="option"><input type="checkbox" name="links" defaultChecked={features.links} /><span><strong>Share links</strong><small>Anyone with a link can open what it points to. Links expire after the default below.</small></span></label>
      <label className="field inline">Default link expiry (days)<input name="linkDays" type="number" min={1} defaultValue={features.linkDays} /></label>
      <label className="option"><input type="checkbox" name="mcp" defaultChecked={features.mcp} /><span><strong>AI assistants (MCP)</strong><small>People can connect Claude and other assistants to their own files. Each assistant asks for permission first and shows in their devices.</small></span></label>
      <div className="setup-actions"><Link className="button" to="/setup/email">Back</Link><button className="primary" type="submit" disabled={busy}>Continue</button></div>
    </form>
  );
}

export function InviteStep({ page, save, busy }: StepProps) {
  const invites = page.invite?.invites ?? [];
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    void save({ people: fields(event).people });
  }
  return (
    <form className="setup-form" onSubmit={submit}>
      {invites.length > 0 && (
        <>
          <table className="invites">
            <thead><tr><th>Person</th><th>Code</th><th>Link</th></tr></thead>
            <tbody>
              {invites.map((i) => (
                <tr key={i.code}><td>{i.name} <small>{i.username}</small></td><td><code>{i.code}</code></td><td><CopyButton text={i.link}>Copy Link</CopyButton></td></tr>
              ))}
            </tbody>
          </table>
          <p className="hint">Send each person their link. Opening it in Attic fills in the server; they choose their own password.</p>
        </>
      )}
      <label className="field">One person per line: name, then username<textarea name="people" rows={4} placeholder={"Jordan Smith, jordan\nRiley Smith, riley"} /></label>
      <div className="setup-actions">
        <Link className="button" to="/setup/features">Back</Link>
        <span>
          <button className="button" type="submit" disabled={busy}>Create invitations</button>{" "}
          <Link className="button primary" to="/setup/complete">Continue</Link>
        </span>
      </div>
    </form>
  );
}

export function Complete({ page, save, busy }: StepProps) {
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    void save({});
  }
  return (
    <form className="setup-form" onSubmit={submit}>
      <table className="endpoints"><tbody>{page.complete!.endpoints.map((e) => <tr key={e.label}><th>{e.label}</th><td>{e.value}</td></tr>)}</tbody></table>
      <div className="apps">
        <div><strong>Attic for Mac</strong><small>Finder integration</small></div>
        <div><strong>iPhone and iPad</strong><small>Files app integration</small></div>
      </div>
      {/* A file from the server, not a page of the app. */}
      <div className="setup-actions"><a className="button" href="/setup/settings.json">Download settings backup</a><button className="primary" type="submit" disabled={busy}>Open Server settings</button></div>
    </form>
  );
}
