import { type FormEvent, useEffect } from "react";
import { Link } from "react-router";
import { Icon } from "../../components/Icon";
import { fields, type StepProps } from "./types";

/// Restoring a move file from another NAS. Once it's done Attic restarts as the old server,
/// and this page goes home when it's back.
export function Restore({ page, save, busy, reload }: StepProps) {
  const restore = page.restore!;
  useEffect(() => {
    if (!restore.done) return;
    const timer = setTimeout(() => window.location.assign("/"), 25_000);
    return () => clearTimeout(timer);
  }, [restore.done]);

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const f = fields(event);
    void save({
      bundle: f.bundle, passphrase: f.passphrase, localName: f.localName,
      stopped: f.stopped === "1", acceptMissing: f.acceptMissing === "1",
    });
  }

  if (restore.done) {
    const check = restore.check;
    const counts = restore.restoredCounts;
    return (
      <form className="setup-form" onSubmit={(e) => e.preventDefault()}>
        <div className="result">
          <Icon name="check" />
          <div><strong>{check?.found} of {check?.checked} files and folders found</strong><p>{counts?.people} people, {counts?.devices} devices and {counts?.shareLinks} share links come along. When Attic starts again it writes back the IDs of {check?.stamped} files the copy didn't keep.</p></div>
        </div>
        <h2>Your devices</h2>
        {restore.oldLocalName
          ? restore.oldLocalName === restore.localName
            ? <p className="hint">This NAS has the old one's name, so the apps reconnect on their own.</p>
            : <p className="hint">The apps knew Attic at home as <strong>{restore.oldLocalName}</strong>; it's now <strong>{restore.localName}</strong>. Apps that also have an away-from-home address learn the new one on their own. Others: rename this NAS to the old name in its network settings and restart Attic, or sign in again in the app.</p>
          : <p className="hint">If the old NAS's address was a name in your own DNS, point it at this NAS now.</p>}
        <p className="hint">If this page doesn't come back in a minute, start Attic: <code>sudo docker start attic</code>. The old NAS's files stay where they are; delete them once you've checked everything here.</p>
      </form>
    );
  }

  const check = restore.check;
  return (
    <form className="setup-form" onSubmit={submit}>
      {restore.bundles.length === 0 ? (
        <p className="notice">No move file here yet. On the old NAS, open Server › Move and make one. It lands in Attic's folder there, so it comes along when you copy the files; or put the downloaded file at the top of <code>{restore.dataFolder}</code>. Then reload this page.</p>
      ) : (
        <>
          <div className="field">Move file</div>
          <div className="choice">
            {restore.bundles.map((b) => (
              <label key={b.path} className="option"><input type="radio" name="bundle" value={b.path} defaultChecked={b.path === restore.selected} disabled={!!b.problem} /><span><strong>{b.serverName ? `${b.serverName}, ${b.createdAt}` : b.display}</strong><small>{b.problem ?? b.display}</small></span></label>
            ))}
          </div>
          <label className="field">Passphrase<input type="password" name="passphrase" autoComplete="off" required autoFocus /></label>
          <p className="hint">The one you chose on the old NAS when you made the move file.</p>
          <label className="field">This NAS's name on the network<input type="text" name="localName" defaultValue={restore.localName} autoCapitalize="none" spellCheck={false} /></label>
          <p className="hint">Browsers and apps reach Attic at home by this name. Using the old NAS's name means nothing changes for your devices.</p>
          {restore.needsConfirm && check && (
            <>
              <div className="result failed">
                <Icon name="alert" />
                <div><strong>{check.found} of {check.checked} files and folders found</strong><p>{check.versionsMissing} of {check.versionsChecked} older versions are missing.</p></div>
              </div>
              {check.missingSpaces.length > 0 && <p className="error">Folders not found: {check.missingSpaces.map((s) => <span key={s}><code>{s}</code> </span>)}</p>}
              {check.missingExamples.length > 0 && <pre className="log">{check.missingExamples.map((m) => m + "\n").join("")}</pre>}
              <label className="option"><input type="checkbox" name="acceptMissing" value="1" /><span><strong>Restore anyway</strong><small>Attic forgets the missing files, with their links and history.</small></span></label>
            </>
          )}
          <label className="option"><input type="checkbox" name="stopped" value="1" required /><span><strong>Attic is stopped on the old NAS</strong><small><code>sudo docker stop attic</code> there, so the two don't both answer for the same server.</small></span></label>
        </>
      )}
      <div className="setup-actions">
        <Link className="button" to="/setup/unlock">Back</Link>
        {restore.bundles.length > 0
          ? <button className="primary" type="submit" disabled={busy}>Check and Restore</button>
          : <button className="button" type="button" onClick={reload}>Reload</button>}
      </div>
    </form>
  );
}
