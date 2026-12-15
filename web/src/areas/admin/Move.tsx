import { type FormEvent, useState } from "react";
import { useDialogs } from "../../components/dialogs";
import { Icon } from "../../components/Icon";
import { LoadError, Loading } from "../../components/Status";
import { errorMessage, get, post } from "../../lib/api";
import { useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import { AdminNav } from "./parts";
import type { MovePage } from "./types";

/// Server › Move: moving Attic to another NAS, and the last file check.
export function Move() {
  useTitle("Move to another NAS – Server");
  const { data, error, reload, setData } = useLoad(() => get<MovePage>("web/admin/move"), []);
  return (
    <>
      <AdminNav />
      <h1>Move to another NAS</h1>
      <p className="lede">Takes everything to a new NAS: files, accounts, devices, two-factor, share links and version history. The apps keep working without signing in again.</p>
      {error ? <LoadError message={error} retry={reload} /> : data ? <MoveSteps page={data} setPage={setData} /> : <Loading />}
    </>
  );
}

function MoveSteps({ page, setPage }: { page: MovePage; setPage: (page: MovePage) => void }) {
  const { confirm } = useDialogs();
  const [passphrase, setPassphrase] = useState("");
  const [again, setAgain] = useState("");
  const [notice, setNotice] = useState<string>();
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);

  async function run(change: () => Promise<MovePage>, done: string) {
    setBusy(true);
    setNotice(undefined);
    setError(undefined);
    try {
      setPage(await change());
      setNotice(done);
    } catch (failure) {
      setError(errorMessage(failure));
    } finally {
      setBusy(false);
    }
  }

  function prepare(event: FormEvent) {
    event.preventDefault();
    if (passphrase.length < page.minimumLength) return setError(`Choose a passphrase of at least ${page.minimumLength} characters.`);
    if (passphrase !== again) return setError("The two passphrases don't match.");
    void run(async () => {
      const next = await post<MovePage>("web/admin/move", { passphrase, confirm: again });
      setPassphrase("");
      setAgain("");
      return next;
    }, "The move file is ready, and Attic is read-only until the move is done.");
  }

  async function cancel() {
    const sure = await confirm({
      title: "Cancel the move?",
      message: "The move file is deleted and people can make changes here again. Don't restore a cancelled move file on the new NAS.",
      confirmTitle: "Cancel the Move",
      destructive: true,
    });
    if (sure) void run(() => post<MovePage>("web/admin/move/cancel"), "The move is cancelled. Attic takes changes again, and the move file is deleted.");
  }

  const check = page.check;
  return (
    <div className="network">
      {notice && <p className="notice" role="status">{notice}</p>}
      {error && <p className="error" role="alert">{error}</p>}

      {page.isMoving ? (
        <>
          <div className="result failed">
            <Icon name="lock" />
            <div><strong>Read-only since {page.startedAt}</strong><p>People can open and download files, but nothing can be added, changed or shared until the new NAS takes over. The apps wait and try again.</p></div>
          </div>
          {page.bundleName && (
            <div className="result">
              <Icon name="check" />
              <div><strong>{page.bundleName}</strong><p>{page.bundleSize}, in <code>{page.bundleDisplay}</code>. It's sealed with your passphrase.</p></div>
              {/* A file from the server, not a page of the app. */}
              <a className="button" href="/server/move/file" download><Icon name="download" />Download</a>
            </div>
          )}
          <h2>Now</h2>
          <ol className="move-steps">
            <li><strong>Copy the files again</strong>, the same way as the first time. This copy is quick: only what changed, plus the move file, which is in Attic's folder. Skip <code>.attic/system</code>.</li>
            <li><strong>Stop Attic here</strong> so the two NAS's don't both answer:{page.usesTailscale && " Tailscale would see the same machine twice."}
              <pre className="log">sudo docker stop attic</pre></li>
            <li><strong>On the new NAS</strong>, open the setup page, unlock it with the token from <code>docker logs attic</code> and choose <strong>Restore from another NAS</strong>. Enter the passphrase. Attic checks every file before it restarts as this server.</li>
          </ol>
          <div>
            <p className="hint">Changed your mind? Cancelling deletes the move file and lets people make changes here again. Don't restore a cancelled move file on the new NAS.</p>
            <div className="setup-actions"><span /><button type="button" disabled={busy} onClick={() => void cancel()}>Cancel the Move</button></div>
          </div>
        </>
      ) : (
        <>
          <h2>How a move works</h2>
          <ol className="move-steps">
            <li><strong>Install Attic on the new NAS</strong> with the install script, and stop at the setup page: don't create an owner there.</li>
            <li><strong>Copy the files</strong> from <code>{page.dataFolder}</code> on this NAS to the new NAS's Attic folder, hidden <code>.attic</code> folder included but not <code>.attic/system</code>. Use Hyper Backup, Shared Folder Sync, a USB disk or rsync (<code>rsync -aHX --exclude=/.attic/system</code>). Attic keeps running while you copy.</li>
            <li><strong>Make the move file</strong> below. Attic turns read-only, so nothing changes after this point, and writes the sealed file into <code>{page.moveFolder}</code>.</li>
            <li><strong>Copy again</strong> to bring over the last changes and the move file, then <strong>stop Attic here</strong>.</li>
            <li><strong>Restore on the new NAS</strong> from its setup page. It checks that every file arrived and gives each its ID back if the copy dropped it.</li>
          </ol>
          <p className="hint">
            {page.localName
              ? <>The apps find Attic at home as <strong>{page.localName}</strong>. Give the new NAS the same name (rename this one first) and they reconnect on their own.</>
              : <>At home, the apps reach Attic at <strong>{page.homeAddress}</strong>. Point that name at the new NAS once it's running.</>}
            {" "}
            {page.hasRemote
              ? `Away from home, ${page.remoteAddress} moves with Attic, and the apps learn the new home address through it.`
              : "With a different name and no away-from-home address, each device has to sign in again."}
          </p>

          <form className="settings" onSubmit={prepare}>
            <h2>Make the move file</h2>
            <p className="hint">The file holds the index and the server's keys, which open everyone's two-factor and sign-ins, so it's sealed with a passphrase. You'll type it on the new NAS. Attic can't recover it.</p>
            <div className="pair">
              <label className="field">Passphrase
                <input type="password" value={passphrase} autoComplete="new-password" minLength={page.minimumLength} required onChange={(event) => setPassphrase(event.target.value)} />
              </label>
              <label className="field">Passphrase again
                <input type="password" value={again} autoComplete="new-password" minLength={page.minimumLength} required onChange={(event) => setAgain(event.target.value)} />
              </label>
            </div>
            <div className="setup-actions"><span className="hint">Attic stays read-only until the move is done or you cancel it.</span><button className="primary" type="submit" disabled={busy}>Make Move File</button></div>
          </form>
        </>
      )}

      {check && (
        <>
          <h2>Last file check</h2>
          <div className={`result${check.ok ? "" : " failed"}`}>
            <Icon name={check.ok ? "check" : "alert"} />
            <div><strong>{check.found} of {check.checked} files and folders in place</strong>
              <p>{check.at}. {check.stamped} got their IDs back, {check.retimed} had their times updated
                {check.missing > 0 && `, ${check.missing} are missing`}
                {check.conflicts > 0 && `, ${check.conflicts} carry another file's ID`}
                {check.unwritable > 0 && `, ${check.unwritable} couldn't be written to`}. {check.versionsMissing} of {check.versionsChecked} older versions are missing.</p></div>
          </div>
          {check.missingSpaces.length > 0 && (
            <p className="error">Folders not found: {check.missingSpaces.map((space) => <code key={space}>{space} </code>)}</p>
          )}
          {check.missingExamples.length > 0 && (
            <details className="helper-log"><summary>Missing</summary><pre className="log">{check.missingExamples.join("\n")}</pre></details>
          )}
        </>
      )}
      <div className="setup-actions">
        <span className="hint">Checks that every file Attic knows is on disk with its ID, and puts back IDs a copy dropped.</span>
        <button type="button" disabled={busy} onClick={() => void run(() => post<MovePage>("web/admin/move/check"), "The file check is done.")}>Check Files</button>
      </div>
    </div>
  );
}
