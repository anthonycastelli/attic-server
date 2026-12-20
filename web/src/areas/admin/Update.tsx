import { useEffect, useRef, useState } from "react";
import { useDialogs } from "../../components/dialogs";
import { Icon } from "../../components/Icon";
import { LoadError, Loading } from "../../components/Status";
import { errorMessage, get, post } from "../../lib/api";
import { day, relative } from "../../lib/format";
import { useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import { AdminNav, CopyButton } from "./parts";
import type { UpdatePage } from "./types";

const socketLine = "- /var/run/docker.sock:/var/run/docker.sock";

/// Server › Update: the running version, the newest release and its notes, and Install.
export function Update() {
  useTitle("Update – Server");
  const { data, error, reload, setData } = useLoad(() => get<UpdatePage>("web/admin/update"), []);
  return (
    <>
      <AdminNav />
      <h1>Update</h1>
      <p className="lede">Attic checks for a new release when it starts and every six hours.</p>
      {error ? <LoadError message={error} retry={reload} /> : data ? <UpdateForm page={data} onChange={setData} /> : <Loading />}
    </>
  );
}

/// How long to wait for the new version to answer before saying something went wrong.
const restartTimeout = 6 * 60_000;

function UpdateForm({ page, onChange }: { page: UpdatePage; onChange: (page: UpdatePage) => void }) {
  const { confirm } = useDialogs();
  const [busy, setBusy] = useState<"check" | "install">();
  const [error, setError] = useState<string>();
  // Set once the updater is running: this server is about to stop, so the page waits for
  // the new one, then reloads.
  const [waitingFor, setWaitingFor] = useState<string>();
  const [waitedTooLong, setWaitedTooLong] = useState(false);
  const installing = page.run?.state === "installing";
  // The version this page was loaded from; a different one answering means it's done.
  const loadedVersion = useRef(page.currentVersion);

  useEffect(() => {
    if (installing && page.run?.to) setWaitingFor(page.run.to);
  }, [installing, page.run?.to]);

  useEffect(() => {
    if (!waitingFor) return;
    const started = Date.now();
    let stopped = false;
    const tick = async () => {
      if (stopped) return;
      try {
        // While Attic restarts this fails; the old server, then the new one, answer it.
        const next = await get<UpdatePage>("web/admin/update");
        if (next.currentVersion !== loadedVersion.current) {
          // The new version answers: load it, so the sidebar and scripts are its own.
          window.location.reload();
          return;
        }
        onChange(next);
        if (next.run?.state !== "installing") {
          // Done, here: it failed and Attic stayed on this version (the log says why).
          setWaitingFor(undefined);
          return;
        }
      } catch {
        // Restarting.
      }
      if (Date.now() - started > restartTimeout) setWaitedTooLong(true);
      setTimeout(tick, 3000);
    };
    const timer = setTimeout(tick, 3000);
    return () => { stopped = true; clearTimeout(timer); };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [waitingFor]);

  async function check() {
    setBusy("check");
    setError(undefined);
    try {
      onChange(await post<UpdatePage>("web/admin/update/check"));
    } catch (failure) {
      setError(errorMessage(failure));
    } finally {
      setBusy(undefined);
    }
  }

  async function install() {
    if (!page.latest) return;
    const ok = await confirm({
      title: `Install Attic ${page.latest.version}?`,
      message: "Attic backs up its index, restarts on the new version and checks it works, which takes a minute or two. "
        + "Uploads and downloads in progress stop and pick up again afterwards. If the new version doesn't start, Attic goes back to this one.",
      confirmTitle: "Install",
    });
    if (!ok) return;
    setBusy("install");
    setError(undefined);
    try {
      const next = await post<UpdatePage>("web/admin/update/install", { version: page.latest.version });
      onChange(next);
      setWaitingFor(page.latest.version);
    } catch (failure) {
      setError(errorMessage(failure));
    } finally {
      setBusy(undefined);
    }
  }

  const latest = page.latest;
  return (
    <div className="update-page">
      {error && <p className="error" role="alert">{error}</p>}

      <div className="update-status">
        <div>
          <div className="small muted">Running</div>
          <div className="value">Attic {page.currentVersion}</div>
        </div>
        <div>
          <div className="small muted">Newest release</div>
          <div className="value">{latest ? `Attic ${latest.version}` : "—"}</div>
          {latest?.publishedAt && <div className="small muted">Released {day(latest.publishedAt)}</div>}
        </div>
        <div className="grow" />
        {page.checksEnabled && (
          <button type="button" onClick={check} disabled={busy !== undefined || !!waitingFor}>
            {busy === "check" ? "Checking…" : "Check Now"}
          </button>
        )}
      </div>
      <p className="hint">
        {!page.checksEnabled
          ? "Checking for releases is turned off (ATTIC_UPDATE_CHECK)."
          : page.checkError
            ? `Couldn't check: ${page.checkError}`
            : page.checkedAt ? `Checked ${relative(page.checkedAt)}.` : "Not checked yet."}
      </p>

      {waitingFor ? (
        <div className="notice warn-note" role="status">
          <Icon name="restore" />
          <span>
            {waitedTooLong
              ? `Attic hasn't come back on ${waitingFor} yet. If it doesn't, check the NAS: docker logs attic-updater.`
              : `Installing Attic ${waitingFor}. Attic restarts on its own; this page reloads when it's back.`}
          </span>
        </div>
      ) : page.updateAvailable && latest ? (
        <div className="notice success">
          <Icon name="spark" />
          <span className="grow">Attic {latest.version} is available.</span>
          {page.installer.available && (
            <button type="button" className="primary" onClick={install} disabled={busy !== undefined}>
              {busy === "install" ? "Starting…" : `Install ${latest.version}`}
            </button>
          )}
        </div>
      ) : latest ? (
        <p className="notice success"><Icon name="check" />Attic is up to date.</p>
      ) : null}

      {page.run && page.run.state !== "installing" && <LastRun run={page.run} />}
      {installing && page.run?.log && <pre className="log update-log">{page.run.log}</pre>}

      {latest?.notesHTML && page.updateAvailable && (
        <section>
          <h2>What's new in {latest.version}</h2>
          <article className="markdown release-notes" dangerouslySetInnerHTML={{ __html: latest.notesHTML }} />
          {latest.url && <p><a href={latest.url} target="_blank" rel="noreferrer">All the notes on GitHub</a></p>}
        </section>
      )}

      {!page.installer.available && (
        <section>
          <h2>Installing updates</h2>
          {page.installer.fix === "socket" ? (
            <>
              <p>{page.installer.reason} To install updates from this page, add this line under <code>volumes:</code> in
                Attic's <code>compose.yml</code>, then run <code>docker compose up -d</code>:</p>
              <pre className="log">{socketLine}</pre>
              <p>Set Attic up with <code>install.sh</code> instead? Run this over SSH; it adds the socket, with the same backup and rollback as an update:</p>
              <pre className="log">{`${page.command} --docker-socket`}</pre>
              <CopyButton text={`${page.command} --docker-socket`} className="small">Copy Command</CopyButton>
              <p className="hint">That gives Attic full control of Docker on your NAS, and through it the NAS itself. Attic only uses it to
                install the newest release, but a flaw in Attic would then reach beyond its container. <a href={page.docsURL} target="_blank" rel="noreferrer">More about the trade-off</a>.</p>
            </>
          ) : (
            page.installer.reason && <p>{page.installer.reason}</p>
          )}
          <p>Or sign in to your NAS over SSH and run:</p>
          <pre className="log">{page.command}</pre>
          <CopyButton text={page.command} className="small">Copy Command</CopyButton>
        </section>
      )}
    </div>
  );
}

function LastRun({ run }: { run: NonNullable<UpdatePage["run"]> }) {
  const when = run.finishedAt ?? run.startedAt;
  const ok = run.state === "succeeded";
  return (
    <section>
      <h2>Last update</h2>
      <p className={`notice ${ok ? "success" : "warn-note"}`}>
        <Icon name={ok ? "check" : "alert"} />
        <span>
          {ok
            ? `Updated from ${run.from ?? "?"} to ${run.to ?? "?"}${when ? ` ${relative(when)}` : ""}.`
            : `The update to ${run.to ?? "?"} didn't finish${when ? ` (${relative(when)})` : ""}. Attic stayed on ${run.from ?? "the version it had"}; what the updater printed says why.`}
        </span>
      </p>
      {run.log && (
        <details className="helper-log">
          <summary>What the updater printed</summary>
          <pre className="log">{run.log}</pre>
        </details>
      )}
    </section>
  );
}
